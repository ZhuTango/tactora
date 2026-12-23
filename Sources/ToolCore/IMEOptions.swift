import Foundation

struct IMEOptions: Codable, Equatable {
    struct AppRule: Codable, Equatable {
        enum Language: String, Codable { case remember, chinese, english }
        var language = Language.remember
        var isPrivate = false
    }
    var packs: Set<String> = ["engineering","product","data","ai","game","photo"]
    var fuzzy: Set<String> = []
    var mixed = true
    var correction = true
    var abbreviation = true
    var dynamicPhrases = true
    var completion = true
    var predictive = true
    var punctuation = true
    var autoPair = true
    var quickTools = true
    var rememberApps = true
    var status = false
    var statistics = true
    var liveTranslation = false
    var continuation = false
    var applications: [String: AppRule] = [:]

    static func load() -> Self {
        guard let data = try? Data(contentsOf: url) else { return Self() }
        let decoder = JSONDecoder()
        if let options = try? decoder.decode(Self.self, from: data) { return options }
        // Preserve app privacy rules when a later version adds optional settings.
        guard let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defaults = try? JSONEncoder().encode(Self()),
              var merged = try? JSONSerialization.jsonObject(with: defaults) as? [String: Any] else { return Self() }
        merged.merge(saved) { _, saved in saved }
        if let updated = try? JSONSerialization.data(withJSONObject: merged),
           let options = try? decoder.decode(Self.self, from: updated) { return options }
        var fallback = Self()
        if let apps = saved["applications"] as? [String: [String: Any]] {
            for (app, rule) in apps where rule["isPrivate"] as? Bool == true {
                fallback.applications[app] = AppRule(isPrivate: true)
            }
        }
        return fallback
    }

    private static var url: URL { IMEPreferences.root.appendingPathComponent("options.json") }

    func save() throws {
        try IMEPreferences.makeDirectory(IMEPreferences.root)
        try JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
        IMEPreferences.notify()
    }
}
