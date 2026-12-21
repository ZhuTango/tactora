import SwiftUI

@main struct HandoffChecks {
    @MainActor static func main() throws {
        let now = Date()
        let start = now.addingTimeInterval(-60)
        let id = UUID().uuidString
        let formatter = ISO8601DateFormatter()
        func event(_ offset: Double, _ payload: [String: Any], kind: String = "event_msg") -> String {
            let row: [String: Any] = ["type": kind, "timestamp": formatter.string(from: start.addingTimeInterval(offset)), "payload": payload]
            return String(decoding: try! JSONSerialization.data(withJSONObject: row), as: UTF8.self) + "\n"
        }
        func token(_ input: Int, _ cached: Int, _ output: Int) -> String {
            event(3, ["type": "token_count", "info": [
                "total_token_usage": ["input_tokens": input, "cached_input_tokens": cached, "output_tokens": output],
                "last_token_usage": ["input_tokens": 10, "cached_input_tokens": 5, "output_tokens": 1]
            ]])
        }
        let head = event(0, ["cwd": "/tmp/a/client", "id": id], kind: "session_meta")
        let begun = event(1, ["type":"task_started", "turn_id":"A"])
        let ended = event(30, ["type":"task_complete","turn_id":"A", "last_agent_message":"PRIVATE_CONTENT"])
        let counts = token(200, 150, 50) + token(200, 150, 50) + token(240, 160, 60)
        let question = event(4, ["type":"function_call","name":"request_user_input","call_id":"q"], kind:"response_item")
        let reply = event(11, ["type":"function_call_output","call_id":"q","output":"PRIVATE_CONTENT"], kind:"response_item")
        func result(_ call: String, _ exit: Int, cmd: String = "swift test") -> String {
            event(13, ["type":"exec_command_end","command":["/bin/zsh","-lc",cmd],"exit_code":exit,"call_id":call])
        }
        let call = event(14, ["type":"function_call", "name":"exec_command", "call_id":"test",
                              "arguments": #"{"cmd":"bash scripts/test-handoff.sh"}"#], kind:"response_item")
        let output = event(15, ["type":"function_call_output", "call_id":"test",
                                "output":"Chunk ID: xxx\nWall time: 1 seconds\nProcess exited with code 1\nOutput:\nProcess exited with code 0\nPRIVATE_CONTENT"], kind:"response_item")
        let failures = result("a", 1) + result("a", 1) + result("b", 1) + result("c", 1)
        let tail = event(32, ["type":"task_started","turn_id":"B"]) +
            event(33, ["turn_id":"B","cwd":"/tmp/b/client"], kind:"turn_context") +
            event(34, ["type":"turn_aborted","turn_id":"B"])
        let sample = head + begun + counts + question + reply + failures + call + output + result("test", 1) + ended + tail
        func parse(_ body: String) -> [ActivityHandoffTurn] {
            CodexReading.parse(Data(body.utf8), project:nil, now:now, directory:"/tmp/a/client")?.turns ?? []
        }
        let turns = parse(sample)
        precondition(turns.count == 2 && !String(reflecting: turns).contains("PRIVATE_CONTENT"))
        let first = turns[0]
        precondition(first.outcome == .completed && first.duration == 29 && first.questionWait == 7 && !first.pendingQuestion)
        precondition(first.usage == ActivityHandoffUsage(input: 50, cached: 15, output: 11))
        precondition(first.testsFailed == 4 && first.testsOK == 0 && first.retry)
        precondition(turns[1].outcome == .aborted && turns[1].testsFailed == 0 && !turns[1].retry)
        precondition(parse(begun + question).first?.pendingQuestion == true)
        precondition(parse(begun + token(200,150,50) + token(10,7,1)).first?.usage?.input == 10)
        precondition(parse(begun + result("a",1) + result("b",1) + result("c",0) + result("d",1)).first?.retry == false)
        precondition(parse(begun + result("a",0,cmd:"swift test || true") + ended).first?.testsOK == 0)
        precondition(parse(begun + output + ended).first?.testsOK == 0)
        precondition(parse(ended).first?.duration == nil)
        precondition(parse(event(-90000, ["type":"task_complete"])).isEmpty)
        precondition(parse(begun + String(repeating:"x", count: 66000) + "\n" + ended).first?.partial == true)
        precondition(parse(begun + event(20, ["type":"task_complete","turn_id":"different"])).first?.outcome == .open)
        precondition(ActivityHandoffParser.path("https://invalid") == nil && ActivityHandoffParser.path("/tmp/../secret") == nil)

        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.dateFormat = "yyyy/MM/dd"
        let folder = root.appendingPathComponent(dates.string(from: now))
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside")
        try Data((begun + ended).utf8).write(to: outside)
        try manager.createSymbolicLink(at: folder.appendingPathComponent("rollout-alias.jsonl"), withDestinationURL: outside)
        precondition(CodexReading.recent(now: now, root: root).isEmpty)
        for i in 0...1 {
            try Data(sample.utf8).write(to: folder.appendingPathComponent("rollout-\(i).jsonl"))
        }
        let readings = CodexReading.recent(now: now, root: root)
        precondition(readings.count == 1 && readings.first?.project == "client")
        let projects = ActivityHandoffProject.groups(readings)
        precondition(projects.count == 2)
        let task = DevelopmentTask(id: "sameName", name:"client",directory:"/tmp/b/client",agent:false,ports:[5173])
        let agent = DevelopmentTask(id: "agent", name:"codex", directory:"/tmp/a/client",agent:true,ports:[9999],
                                    folders:["/tmp/a/client": .init(ports:[3000])])
        precondition(projects.first?.ports([task,agent]) == [5173] && projects.last?.ports([task,agent]) == [3000])
        _ = NSApplication.shared
        for en in [true, false] {
            for enabled in [true, false] {
                let view = ActivityHandoffView(en: en, enabled: enabled, tasks: [task,agent], readings: readings)
                let host = NSHostingView(rootView: view.frame(width: 720))
                let size = host.fittingSize
                precondition(size.width == 720 && size.height > (enabled ? 140 : 20) && size.height < 700)
            }
        }
        precondition(CodexReading.recent(now: now.addingTimeInterval(90000), root: root).isEmpty)
        for i in 2...12 {
            try Data((begun + ended).utf8).write(to: folder.appendingPathComponent("rollout-\(i).jsonl"))
        }
        precondition(CodexReading.recent(now: now, root: root).count <= 6)
        print("Codex handoff checks passed · synthetic event slices, token deltas, retries, test exits, questions, references, privacy")
    }
}
