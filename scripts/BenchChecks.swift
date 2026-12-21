import SwiftUI

@main struct BenchChecks {
    static func rejects(_ body: () throws -> Void) {
        do { try body(); fatalError("Unexpected valid result") } catch {}
    }

    @MainActor static func main() async throws {
        let response = Data(#"{"model":"test:local","done":true,"eval_count":40,"eval_duration":2000000000,"prompt_eval_count":16,"load_duration":120000000}"#.utf8)
        let imported = try BenchResult.fromJSON(response)
        precondition(imported.rate == 20 && imported.load == 0.12 && imported.tokens == 40)
        precondition(imported.imported && imported.first == nil && imported.promptTokens == 16)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try response.write(to: file)
        let offline = try await BenchResult.readFile(file)
        precondition(offline.rate == 20)
        rejects { _ = try BenchResult.fromJSON(Data(repeating: 32, count: BenchClient.limit + 1)) }
        for bad in [#"{"model":"m","done":false,"eval_count":1,"eval_duration":1}"#,
                    #"{"model":"m","done":true,"eval_count":1,"eval_duration":0}"#,
                    #"{"model":"m","done":true,"eval_count":-3,"eval_duration":2}"#,
                    #"{"model":"m","done":true,"eval_count":1,"eval_duration":1,"error":"failure"}"#,
                    #"{"model":"a\nb","done":true,"eval_count":1,"eval_duration":1}"#] {
            rejects { _ = try BenchResult.fromJSON(Data(bad.utf8)) }
        }
        let store = BenchStore()
        for _ in 0...9 { store.add(try BenchResult.fromJSON(response)) }
        precondition(store.results.count == 6 && store.reference == store.results[1].id)
        store.clear()
        precondition(store.results.isEmpty && store.reference == nil)

        let port = UInt16(CommandLine.arguments[1])!
        let items = try await BenchClient(testPort: port).models()
        precondition(items.count == 1 && items[0].name == "test:local")
        let model = items[0]
        rejects {
            try BenchClient.verifyShow(Data(#"{"remote_model":"cloud","details":{"format":"gguf","quantization_level":"Q4_0"},"model_info":{"general.architecture":"test"}}"#.utf8), selected: model)
        }
        var stream = BenchStream()
        try stream.accept(Data(#"{"done":false,"response":""}"#.utf8), elapsed: 0.1)
        try stream.accept(Data(#"{"done":false,"thinking":"one"}"#.utf8), elapsed: 0.3)
        rejects { _ = try stream.finish(model: model, warm: nil, memory: BenchMemory()) }
        try stream.accept(response, elapsed: 2.4)
        let recorded = try stream.finish(model: model, warm: nil, memory: BenchMemory())
        precondition(recorded.first == 0.3 && recorded.quantization == "Q4_0")
        rejects { try stream.accept(response, elapsed: 2.4) }

        let result = try await BenchClient(testPort: port).run(model)
        precondition(!result.imported && result.first != nil && result.rate == 8 && result.warm == false)
        precondition((result.memory?.samples ?? 0) >= 2)
        do { _ = try await BenchClient(testPort: port).models(); fatalError("Accepted redirect") }
        catch BenchIssue.unavailable {}
        let slow = Task { try await BenchClient(testPort: port).models() }
        try await Task.sleep(nanoseconds: 250_000_000)
        let start = ProcessInfo.processInfo.systemUptime
        slow.cancel()
        do { _ = try await slow.value; fatalError("Should cancel") } catch {}
        precondition(ProcessInfo.processInfo.systemUptime - start < 2)
        print("Bench checks passed: offline import, metrics, comparison retention, local-only filtering, streaming, redirects and cancellation")
    }
}
