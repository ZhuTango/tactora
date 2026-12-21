import Foundation

struct ActivityHandoffTurn {
    enum Outcome { case open, completed, aborted }
    var directory: String?
    var last: Date
    var started: Date?
    var outcome: Outcome = .open
    var usage: ActivityHandoffUsage?
    var testsOK = 0
    var testsFailed = 0
    var retry = false
    var pendingQuestion = false
    var questionWait: TimeInterval?
    var partial = false

    var duration: TimeInterval? {
        guard outcome != .open, let started, started <= last else { return nil }
        return last.timeIntervalSince(started)
    }
}

struct ActivityHandoffUsage: Equatable {
    var input: Int
    var cached: Int
    var output: Int

    init?(_ object: Any?) {
        guard let dict = object as? [String: Any],
              let input = dict["input_tokens"] as? Int, let cached = dict["cached_input_tokens"] as? Int,
              let output = dict["output_tokens"] as? Int,
              (0...1_000_000_000_000).contains(input), (0...input).contains(cached),
              (0...1_000_000_000_000).contains(output) else { return nil }
        self.init(input: input, cached: cached, output: output)
    }

    init(input: Int = 0, cached: Int = 0, output: Int = 0) {
        self.input = input
        self.cached = cached
        self.output = output
    }

    static func + (a: Self, b: Self) -> Self {
        Self(input: a.input + b.input, cached: a.cached + b.cached, output: a.output + b.output)
    }

    func change(from old: Self) -> Self? {
        guard input >= old.input, cached >= old.cached, output >= old.output, cached - old.cached <= input - old.input else { return nil }
        return Self(input: input - old.input, cached: cached - old.cached, output: output - old.output)
    }
}

// One parser per rollout file. Temporary IDs and command fingerprints are
// discarded when the read finishes. The monitor keeps only ActivityHandoffTurn.
struct ActivityHandoffParser {
    private var directory: String?
    private var current: ActivityHandoffTurn?
    private var finished = [ActivityHandoffTurn]()
    private var turnID: String?
    private var previous: ActivityHandoffUsage?
    private var pending = [String: Command]()
    private var questions = [String: Date]()
    private var results = Set<String>()
    private var lastFailure: (key: Int, exit: Int, count: Int)?
    private var uncertain = false

    init(directory: String?) { self.directory = directory }
    var turns: [ActivityHandoffTurn] { finished + (current.map { [$0] } ?? []) }

    static func path(_ value: Any?) -> String? {
        guard let raw = value as? String, raw.hasPrefix("/"), raw != "/", !raw.hasPrefix("//"),
              raw.utf8.count < 4096, raw.rangeOfCharacter(from: .controlCharacters) == nil,
              !raw.split(separator: "/").contains("..") else { return nil }
        return raw
    }

    mutating func gap() {
        pending.removeAll()
        lastFailure = nil
        previous = nil
        uncertain = true
        current?.partial = true
        questions.removeAll()
        current?.pendingQuestion = false
    }

    private mutating func finish() {
        if let current { finished.append(current) }
        current = nil
        turnID = nil
        pending.removeAll()
        results.removeAll()
        questions.removeAll()
        lastFailure = nil
        uncertain = false
    }

    mutating func receive(kind: String, payload: [String: Any], at time: Date) {
        let type = payload["type"] as? String ?? ""
        let id = payload["turn_id"] as? String
        if kind == "turn_context" {
            if let id, let turnID, turnID != id { finish() }
            directory = Self.path(payload["cwd"])
            current?.directory = directory
            turnID = id ?? turnID
            uncertain = false
            return
        }
        if kind == "event_msg" && type == "task_started" {
            if uncertain { directory = nil }
            if let id, turnID == id, current?.started != nil { return }
            finish()
            turnID = id
            current = ActivityHandoffTurn(directory: directory, last: time, started: time)
            return
        }
        if kind == "event_msg" && ["task_complete", "turn_aborted"].contains(type) {
            if (uncertain && (id == nil || turnID == nil)) || (id != nil && turnID != nil && turnID != id) { finish(); directory = nil }
            if current == nil { current = ActivityHandoffTurn(directory: directory, last: time, partial: true) }
            current?.outcome = type == "task_complete" ? .completed : .aborted
            current?.last = time
            current?.pendingQuestion = false
            finish()
            return
        }
        guard !uncertain, id == nil || turnID == nil || id == turnID else { return }
        if kind == "event_msg", type == "token_count", let info = payload["info"] as? [String: Any],
           let total = ActivityHandoffUsage(info["total_token_usage"]) {
            guard total != previous else { return }
            defer { previous = total }
            // The first cumulative value may include hours outside the tail.
            // Only include the explicitly reported last increment in that case.
            let increment = previous.map { total.change(from: $0) } ?? ActivityHandoffUsage(info["last_token_usage"])
            guard let increment, total.change(from: increment) != nil else { return }
            if current == nil { current = ActivityHandoffTurn(directory: directory, last: time, partial: true) }
            let sum = (current?.usage ?? ActivityHandoffUsage()) + increment
            current?.usage = sum
            current?.last = time
            return
        }
        guard let call = payload["call_id"] as? String, !call.isEmpty, !results.contains(call) else { return }
        if kind == "response_item" && type == "function_call" {
            if current == nil { current = ActivityHandoffTurn(directory: directory, last: time, partial: true) }
            switch payload["name"] as? String {
            case "request_user_input":
                questions[call] = time
                current?.pendingQuestion = true
            case "exec_command":
                if let args = payload["arguments"] as? String,
                   let json = try? JSONSerialization.jsonObject(with: Data(args.utf8)) as? [String: Any],
                   let cmd = json["cmd"] as? String {
                    pending[call] = Command(cmd)
                }
            default: lastFailure = nil
            }
        } else if kind == "response_item" && type == "function_call_output" {
            if let asked = questions.removeValue(forKey: call), asked <= time {
                let wait = (current?.questionWait ?? 0) + time.timeIntervalSince(asked)
                current?.questionWait = wait
                current?.pendingQuestion = !questions.isEmpty
                return
            }
            guard let command = pending.removeValue(forKey: call),
                  let output = payload["output"] as? String, let exit = Self.transportExit(output) else { lastFailure = nil; return }
            record(command, call: call, exit: exit, time: time)
        } else if kind == "event_msg" && type == "exec_command_end",
                  let exit = payload["exit_code"] as? Int, let args = payload["command"] as? [String], !args.isEmpty {
            let cmd = args.count == 3 && ["-c", "-lc"].contains(args[1]) ? args[2] : args.joined(separator: " ")
            pending.removeValue(forKey: call)
            record(Command(cmd), call: call, exit: exit, time: time)
        }
    }

    private mutating func record(_ command: Command, call: String, exit: Int, time: Date) {
        guard results.insert(call).inserted else { return }
        if current == nil { current = ActivityHandoffTurn(directory: directory, last: time, partial: true) }
        current?.last = time
        if command.test {
            if exit == 0 { current?.testsOK += 1 } else { current?.testsFailed += 1 }
        }
        guard exit != 0 else { lastFailure = nil; return }
        let same = lastFailure?.key == command.key && lastFailure?.exit == exit
        let count = same ? (lastFailure?.count ?? 0) + 1 : 1
        lastFailure = (command.key, exit, count)
        if count >= 3 { current?.retry = true }
    }

    // Match only the tool's metadata header. A test printing "exit code 0"
    // in its own stdout must never override the transport result.
    private static func transportExit(_ output: String) -> Int? {
        let lines = output.prefix(512).split(separator: "\n", maxSplits: 4)
        guard lines.count >= 3, lines[0].hasPrefix("Chunk ID: "), lines[1].hasPrefix("Wall time: "),
              lines[2].hasPrefix("Process exited with code ") else { return nil }
        return Int(lines[2].dropFirst("Process exited with code ".count))
    }

    private struct Command {
        let key: Int
        let test: Bool
        init(_ command: String) {
            key = command.hashValue
            guard command.rangeOfCharacter(from: CharacterSet(charactersIn: ";&|\n`$><")) == nil else {
                test = false
                return
            }
            let words = command.split(whereSeparator: \.isWhitespace)
            let prefix = words.prefix(2).joined(separator: " ")
            let script = ["bash", "sh"].contains(words.first ?? "") ? words.dropFirst().first : words.first
            test = ["swift test", "go test", "cargo test", "npm test", "pnpm test", "yarn test"].contains(prefix)
                || (words.first == "xcodebuild" && words.contains("test"))
                || words.first == "pytest" || ["python -m pytest", "python3 -m pytest"].contains(words.prefix(3).joined(separator: " "))
                || (script?.hasPrefix("scripts/test-") == true && script?.hasSuffix(".sh") == true)
        }
    }
}

struct ActivityHandoffProject {
    let directory: String?
    let turns: [ActivityHandoffTurn]

    static func groups(_ readings: [CodexReading]) -> [Self] {
        let grouped = Dictionary(grouping: readings.flatMap(\.turns), by: \.directory)
        return grouped.map { Self(directory: $0.key, turns: $0.value.sorted { $0.last > $1.last }) }
            .sorted { ($0.turns.first?.last ?? .distantPast) > ($1.turns.first?.last ?? .distantPast) }
    }

    // Directory match is evidence of the same project, not proof that the
    // listening service was started by any particular session.
    func ports(_ tasks: [DevelopmentTask]) -> [Int] {
        guard let directory else { return [] }
        var matches = Set<Int>()
        for task in tasks {
            if task.agent {
                if let folder = task.folders[directory] { matches.formUnion(folder.ports) }
            } else if task.directory == directory { matches.formUnion(task.ports) }
        }
        return matches.filter { (1...65535).contains($0) }.sorted()
    }
}
