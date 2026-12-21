import Foundation

/// Only time buckets and byte counts are retained. No process, profile, host or node identifiers.
struct ProxyBucket: Codable, Identifiable, Equatable {
    let id: Date
    var up: Int64
    var down: Int64
}

struct ProxyUsage {
    struct Sample: Equatable {
        let date: Date
        let up: Double
        let down: Double
    }
    private var previous: TimeInterval?
    private(set) var recent: [Sample] = []
    private(set) var hours: [ProxyBucket] = []
    private(set) var sessionUp: Int64 = 0
    private(set) var sessionDown: Int64 = 0
    private let defaults: UserDefaults
    private static let key = "proxy.hourlyBytes.v1"
    private var lastWrite = -Double.infinity
    private var dirty = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let archived = try? JSONDecoder().decode([ProxyBucket].self, from: data) {
            hours = archived.suffix(24 * 31).filter { $0.id.timeIntervalSinceNow >= -31 * 86400 && $0.up >= 0 && $0.down >= 0 }
        }
    }

    mutating func stop() {
        flush()
        previous = nil
        recent = []
        sessionUp = 0
        sessionDown = 0
    }

    mutating func clear() {
        hours = []
        dirty = false
        defaults.removeObject(forKey: Self.key)
    }

    mutating func flush() {
        guard dirty, let data = try? JSONEncoder().encode(hours) else { return }
        defaults.set(data, forKey: Self.key)
        dirty = false
    }

    mutating func record(upload: Int64, download: Int64, at now: Date = Date(),
                         uptime: TimeInterval = ProcessInfo.processInfo.systemUptime, save: Bool) {
        guard upload >= 0, download >= 0 else { return }
        let dt = previous.map { uptime - $0 }
        guard (dt ?? 1) > 0 else { return }
        let up = upload < sessionUp ? upload : upload - sessionUp
        let down = download < sessionDown ? download : download - sessionDown
        sessionUp = upload
        sessionDown = download
        previous = uptime

        if let dt, dt < 15 {
            recent.append(Sample(date: now, up: Double(up) / dt, down: Double(down) / dt))
            recent.removeAll { now.timeIntervalSince($0.date) > 60 }
        } else { recent = [] }
        guard save else { return }
        let hour = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 3600) * 3600)
        if up > 0 || down > 0 {
            if hours.last?.id == hour {
                let i = hours.count - 1
                hours[i].up += up
                hours[i].down += down
            } else {
                hours.append(ProxyBucket(id: hour, up: up, down: down))
                hours.removeAll { now.timeIntervalSince($0.id) > 31 * 86400 }
                if hours.count > 744 { hours.removeFirst(hours.count - 744) }
            }
            dirty = true
        }
        if uptime - lastWrite >= 60 { flush(); lastWrite = uptime }
    }

    func days(_ count: Int, ending now: Date = Date(), calendar: Calendar = .current) -> [ProxyBucket] {
        let today = calendar.startOfDay(for: now)
        let grouped = Dictionary(grouping: hours) { calendar.startOfDay(for: $0.id) }
        return (0..<count).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return (grouped[day] ?? []).reduce(into: ProxyBucket(id: day, up: 0, down: 0)) {
                $0.up += $1.up
                $0.down += $1.down
            }
        }
    }

    static func format(_ amount: Double, speed: Bool = false) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var number = max(0, amount)
        var index = 0
        while number >= 1000 && index < units.count - 1 { index += 1; number /= 1000 }
        let value = String(format: index > 0 && number < 100 ? "%.1f" : "%.0f", number)
        return value + " " + units[index] + (speed ? "/s" : "")
    }
}
