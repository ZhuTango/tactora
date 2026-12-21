import Foundation

enum ProxyTraffic {
    struct App: Identifiable {
        let id: String
        let connections: [ProxyConnection]
        var upload: Int64 { connections.reduce(0) { $0 + $1.upload } }
        var download: Int64 { connections.reduce(0) { $0 + $1.download } }
    }

    static func apps(_ rows: [ProxyConnection]) -> [App] {
        Dictionary(grouping: rows, by: \.app).map { App(id: $0.key, connections: $0.value) }.sorted {
            if $0.connections.count != $1.connections.count { return $0.connections.count > $1.connections.count }
            return $0.id.localizedStandardCompare($1.id) == .orderedAscending
        }
    }

    static func filter(_ rows: [ProxyConnection], query: String, app: String?) -> [ProxyConnection] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // A jump from System Monitor must never match a hostname or rule that
        // happens to contain the app's name. Match the main bundle and helpers.
        if query.lowercased().hasPrefix("app:") {
            let name = String(query.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            return rows.filter { row in
                (app == nil || app == row.app) &&
                (name.isEmpty || row.app.caseInsensitiveCompare(name) == .orderedSame ||
                    row.process.caseInsensitiveCompare(name) == .orderedSame)
            }
        }
        return rows.filter { row in
            guard app == nil || app == row.app else { return false }
            if query.isEmpty { return true }
            let fields = [row.title, row.detail, row.processPath, row.destinationIP, row.sourceIP, row.rulePayload, row.inbound]
            return fields.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }
}
