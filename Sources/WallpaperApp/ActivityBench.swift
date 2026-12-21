import Foundation
import Darwin

enum BenchIssue: Error {
    case unavailable, invalid, notLocal, noModels, busy, timeout, unreadable, tooLarge
}

struct BenchMemory {
    var initial: Double?
    var peak: Double?
    var pressure: Int32?
    var samples = 0

    mutating func sample() {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / 4)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &vm) {
            host_statistics64(host, HOST_VM_INFO64,
                              UnsafeMutableRawPointer($0).assumingMemoryBound(to: integer_t.self), &count)
        }
        if status == KERN_SUCCESS {
            let pages = Double(vm.internal_page_count) - Double(vm.purgeable_count)
                + Double(vm.wire_count) + Double(vm.compressor_page_count)
            let bytes = min(Double(ProcessInfo.processInfo.physicalMemory), max(0, pages * Double(getpagesize())))
            if samples == 0 { initial = bytes }
            peak = max(peak ?? 0, bytes)
            samples += 1
        }
        var level: Int32 = 0
        var length = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &length, nil, 0) == 0,
           [1, 2, 4].contains(level) {
            pressure = max(pressure ?? 1, level)
        }
    }
}

private actor BenchSampler {
    var memory = BenchMemory()

    func take() -> BenchMemory {
        memory.sample()
        return memory
    }
}

struct BenchModel: Decodable, Hashable, Identifiable {
    struct Details: Decodable, Hashable {
        let format: String?
        let quantization_level: String?
    }

    let name: String
    let digest: String
    let size: Int64
    let details: Details?
    let remote_host: String?
    let remote_model: String?
    var id: String { name }
    var quantization: String { details?.quantization_level ?? "—" }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 160 && name.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || [45, 46, 47, 58, 95].contains($0)
        }
    }

    var local: Bool {
        guard Self.validName(name), !name.lowercased().contains("cloud"),
              !name.contains(".."), size > 0, details?.format == "gguf",
              Self.validName(quantization), remote_host == nil, remote_model == nil else { return false }
        let hash = digest.hasPrefix("sha256:") ? digest.dropFirst(7) : digest[...]
        return hash.count == 64 && hash.allSatisfy(\.isHexDigit)
    }
}

struct BenchResult: Identifiable {
    let id = UUID()
    let name: String
    let quantization: String?
    let warm: Bool?
    let first: Double?
    let rate: Double
    let load: Double?
    let tokens: Int
    let promptTokens: Int?
    let memory: BenchMemory?
    var imported: Bool { memory == nil }

    static func fromJSON(_ data: Data) throws -> Self {
        guard data.count <= BenchClient.limit else { throw BenchIssue.tooLarge }
        return try JSONDecoder().decode(BenchEvent.self, from: data).result()
    }

    static func readFile(_ url: URL) async throws -> Self {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw BenchIssue.unreadable
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try fromJSON(file.read(upToCount: BenchClient.limit + 1) ?? Data())
    }
}

// Only metrics and the model label leave the request. Generated text is never stored in a result.
private struct BenchEvent: Decodable {
    var model: String?
    var response: String?
    var thinking: String?
    var done: Bool?
    var error: String?
    var eval_count: Int?
    var eval_duration: Int64?
    var load_duration: Int64?
    var prompt_eval_count: Int?

    func result(selected: BenchModel? = nil, first: Double? = nil, warm: Bool? = nil,
                memory: BenchMemory? = nil) throws -> BenchResult {
        guard done == true, error == nil, let model, BenchModel.validName(model),
              selected == nil || selected?.name == model,
              let count = eval_count, count > 0, let ns = eval_duration, ns > 0 else {
            throw BenchIssue.invalid
        }
        let rate = Double(count) * 1e9 / Double(ns)
        return BenchResult(name: model, quantization: selected?.quantization, warm: warm, first: first,
                           rate: rate, load: load_duration.flatMap { $0 >= 0 ? Double($0) / 1e9 : nil },
                           tokens: count, promptTokens: prompt_eval_count.flatMap { $0 >= 0 ? $0 : nil },
                           memory: memory)
    }
}

struct BenchStream {
    private var event: BenchEvent?
    private var first: Double?

    mutating func accept(_ line: Data, elapsed: Double) throws {
        if line.isEmpty || line == Data([13]) { return }
        let part = try JSONDecoder().decode(BenchEvent.self, from: line)
        guard event == nil, part.error == nil else { throw BenchIssue.invalid }
        if first == nil, part.response?.isEmpty == false || part.thinking?.isEmpty == false { first = elapsed }
        if part.done == true { event = part }
    }

    func finish(model: BenchModel, warm: Bool?, memory: BenchMemory) throws -> BenchResult {
        guard let event else { throw BenchIssue.invalid }
        return try event.result(selected: model, first: first, warm: warm, memory: memory)
    }
}

private final class BenchLocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct BenchClient {
    static let limit = 2 * 1024 * 1024
    private struct Tags: Decodable { let models: [BenchModel] }
    private struct Running: Decodable {
        struct Loaded: Decodable { let digest: String }
        let models: [Loaded]
    }

    // Never accept a server URL, proxy or redirect supplied by model metadata, preferences or a file.
    private enum Endpoint: String { case tags, show, ps, generate }
    private let session: URLSession
    private var port: UInt16 = 11434

#if BENCH_TEST
    init(testPort: UInt16) {
        self.init()
        port = testPort
    }
#endif

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                                            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
        config.timeoutIntervalForResource = 90
        session = URLSession(configuration: config, delegate: BenchLocalOnly(), delegateQueue: nil)
    }

    private func request(_ endpoint: Endpoint, body: [String: Any]? = nil,
                         onLine: ((Data, TimeInterval) throws -> Void)? = nil) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/" + endpoint.rawValue)!)
        request.timeoutInterval = endpoint == .generate ? 60 : 5
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let start = ProcessInfo.processInfo.systemUptime
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw BenchIssue.unavailable }
        guard http.expectedContentLength <= Self.limit else { throw BenchIssue.tooLarge }
        var data = Data(), total = 0
        for try await byte in bytes {
            total += 1
            guard total <= Self.limit else { throw BenchIssue.tooLarge }
            if total % 4096 == 0 { try Task.checkCancellation() }
            if let onLine, byte == 10 {
                try onLine(data, ProcessInfo.processInfo.systemUptime - start)
                data.removeAll(keepingCapacity: true)
            } else {
                data.append(byte)
            }
        }
        if let onLine, !data.isEmpty { try onLine(data, ProcessInfo.processInfo.systemUptime - start) }
        return data
    }

    static func localModels(_ data: Data) throws -> [BenchModel] {
        var seen = Set<String>()
        let models = try JSONDecoder().decode(Tags.self, from: data).models
            .filter { $0.local && seen.insert($0.name).inserted }
        guard !models.isEmpty else { throw BenchIssue.noModels }
        return Array(models.prefix(100))
    }

    static func verifyShow(_ data: Data, selected: BenchModel) throws {
        guard selected.local, let info = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              info["remote_host"] == nil, info["remote_model"] == nil,
              let details = info["details"] as? [String: Any], details["format"] as? String == "gguf",
              details["quantization_level"] as? String == selected.quantization,
              let metadata = info["model_info"] as? [String: Any],
              let architecture = metadata["general.architecture"] as? String, !architecture.isEmpty else {
            throw BenchIssue.notLocal
        }
    }

    func models() async throws -> [BenchModel] {
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            try Self.localModels(await request(.tags))
        } onCancel: { session.invalidateAndCancel() }
    }

    func run(_ model: BenchModel) async throws -> BenchResult {
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            guard model.local, try Self.localModels(await request(.tags)).contains(model) else {
                throw BenchIssue.notLocal
            }
            try Self.verifyShow(await request(.show, body: ["model": model.name]), selected: model)
            let running = try? JSONDecoder().decode(Running.self, from: await request(.ps))
            let warm = running?.models.contains { $0.digest == model.digest }
            let sensor = BenchSampler()
            let baseline = await sensor.take()
            guard baseline.pressure != 4, baseline.pressure != 2 else { throw BenchIssue.busy }
            let samples = Task {
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 500_000_000) } catch { break }
                    if await sensor.take().pressure == 4 { session.invalidateAndCancel(); break }
                }
            }
            defer { samples.cancel() }
            var stream = BenchStream()
            let body: [String: Any] = [
                "model": model.name, "raw": true, "stream": true,
                "prompt": "List the integers from 1 to 100 separated by spaces. Start with 1.",
                "options": ["num_predict": 64, "num_ctx": 1024, "temperature": 0, "seed": 42]
            ]
            do {
                _ = try await request(.generate, body: body) { try stream.accept($0, elapsed: $1) }
            } catch {
                if await sensor.take().pressure == 4 { throw BenchIssue.busy }
                throw error
            }
            try Task.checkCancellation()
            let final = await sensor.take()
            guard final.pressure != 4 else { throw BenchIssue.busy }
            return try stream.finish(model: model, warm: warm, memory: final)
        } onCancel: { session.invalidateAndCancel() }
    }
}
