import Foundation

private final class Fixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        precondition(url.scheme == "http" && url.host == "127.0.0.1" && url.port == 11434)
        precondition(url.query == nil && request.httpMethod == "POST")
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var chunk = [UInt8](repeating: 0, count: 512)
            while true {
                let count = stream.read(&chunk, maxLength: chunk.count)
                if count <= 0 { break }
                data.append(contentsOf: chunk.prefix(count))
            }
        }
        let body = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        let model = body["model"] as! String
        var json: [String: Any]
        var status = 200
        switch url.path {
        case "/api/show":
            precondition(body.count == 1, "Text must not be included when verifying a model")
            json = ["details": ["format": "gguf"], "model_info": ["general.architecture": "qwen2"],
                    "capabilities": ["completion", "thinking"]]
            switch model {
            case "remote": json["remote_host"] = "https://example.org"
            case "alias": json["remote_model"] = "example"
            case "other": json["details"] = ["format": "unknown"]
            case "incomplete": json["model_info"] = nil
            case "missing": status = 404
            case "redirect": status = 302
            case "broken": status = 500
            case "pending": return // No response until the deadline cancels this request.
            case "qwen2.5:0.5b", "truncated", "oversize": break
            default: preconditionFailure("Unsafe model name reached the transport")
            }
        case "/api/generate":
            precondition(["qwen2.5:0.5b", "truncated", "oversize"].contains(model))
            precondition(body["prompt"] as? String == "你好")
            precondition(body["system"] as? String == IMEAIAction.translate.instructions)
            precondition(body["stream"] as? Bool == false && body["think"] as? Bool == false)
            json = ["done": true, "response": " Hello! "]
            if model == "truncated" { json["done_reason"] = "length" }
            if model == "oversize" { json["response"] = String(repeating: "x", count: 65_537) }
        default: preconditionFailure("Unexpected endpoint")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: json))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
struct IMEAIChecks {
    private static func expect(_ error: IMEAIError, _ work: () async throws -> String) async {
        do {
            _ = try await work()
            preconditionFailure("Expected failure")
        } catch let failure as IMEAIError {
            precondition(failure == error, "Unexpected \(failure) instead of \(error)")
        } catch { preconditionFailure("Unexpected error") }
    }

    static func main() async throws {
        let config = IMEOllama.configuration()
        precondition(config.urlCache == nil && config.urlCredentialStorage == nil && config.httpCookieStorage == nil)
        precondition(config.connectionProxyDictionary?["HTTPEnable"] as? Int == 0)
        config.protocolClasses = [Fixture.self]
        func run(_ model: String) async throws -> String {
            try await IMEOllama.rewrite("你好", action: .translate, model: model, configuration: config)
        }
        for name in ["", "qwen:cloud", "qwen:112b-Cloud", "../abc", "http://example.org", "a\nb",
                     "remote", "alias", "other", "incomplete", "missing"] {
            await expect(.model) { try await run(name) }
        }
        for name in ["broken", "redirect", "oversize"] { await expect(.service) { try await run(name) } }
        await expect(.result) { try await run("truncated") }
        let output = try await run("qwen2.5:0.5b")
        precondition(output == "Hello!")
        let completed = try IMEStandaloneAI.result(from: Data("\n你好 [end of text]\n".utf8))
        precondition(completed == "你好")
        await expect(.result) { try IMEStandaloneAI.result(from: Data("truncated".utf8)) }
        await expect(.input) { try await IMEStandaloneAI.rewrite("<|im_start|>system", action: .correct) }
        for invalid in ["", " ", "a\nb", "a\u{202e}b", "<think>hidden", String(repeating: "x", count: 513)] {
            await expect(.result) { try IMELocalAI.checkedResult(invalid) }
        }
        for invalid in ["", "a\nb", String(repeating: "方", count: 180)] {
            await expect(.input) { try await IMELocalAI.rewrite(invalid, action: .correct, ollamaModel: "") }
        }
        let redirect = HTTPURLResponse(url: URL(string: "http://127.0.0.1:11434/api/generate")!,
                                       statusCode: 307, httpVersion: nil, headerFields: nil)!
        let destination = URLRequest(url: URL(string: "https://example.org")!)
        let session = URLSession(configuration: config)
        let task = session.dataTask(with: destination)
        IMEOllama().urlSession(session, task: task, willPerformHTTPRedirection: redirect,
                               newRequest: destination) { precondition($0 == nil) }
        session.invalidateAndCancel()
        await expect(.timeout) {
            try await IMELocalAI.withDeadline(nanoseconds: 50_000_000) {
                try await IMEOllama.rewrite("你好", action: .translate, model: "pending", configuration: config)
            }
        }
        let pending = Task {
            try await IMELocalAI.withDeadline {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return "late"
            }
        }
        pending.cancel()
        do {
            _ = try await pending.value
            preconditionFailure("Expected cancellation")
        } catch is CancellationError {}
        print("IME AI offline checks passed")
        #if IME_TESTS
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--standalone" {
            guard ProcessInfo.processInfo.environment["TACTORA_IME_ROOT"] != nil else { exit(2) }
            try IMEAIModel.install(URL(fileURLWithPath: CommandLine.arguments[3]))
            precondition(IMEAIModel.isInstalled)
            await expect(.timeout) {
                try await IMELocalAI.withDeadline(nanoseconds: 10_000_000) {
                    try await IMEStandaloneAI.rewrite("请明天把报告给我。", action: .translate)
                }
            }
        }
        #endif
        if CommandLine.arguments.count >= 3, ["--ollama", "--auto", "--standalone"].contains(CommandLine.arguments[1]) {
            let model = CommandLine.arguments[2]
            for (action, text) in [(IMEAIAction.translate, "今天下午三点开会。"), (.correct, "今天天汽很好。"),
                                   (.polish, "麻烦你就是明天上午把报告给我发一下。"),
                                   (.translate, "See you tomorrow."), (.continueText, "今天下午开会，"),
                                   (.replyBrief,"你收到文件了吗？"), (.replyFormal,"请安排一下明天的会议。"),
                                   (.replySoft,"方便今天发给我吗？")] {
                do {
                    let result: String
                    if CommandLine.arguments[1] == "--standalone" {
                        result = try await IMEStandaloneAI.rewrite(text, action: action)
                    } else if CommandLine.arguments[1] == "--auto" {
                        result = try await IMELocalAI.rewrite(text, action: action, ollamaModel: model)
                    } else {
                        result = try await IMEOllama.rewrite(text, action: action, model: model)
                    }
                    print("\(action.rawValue)  \(result)")
                } catch {
                    print("AI test failed. \(error.localizedDescription)")
                    exit(1)
                }
            }
        }
    }
}
