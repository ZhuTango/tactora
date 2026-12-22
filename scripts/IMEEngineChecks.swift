#if !IME_TESTS
#error("Only run inside the IME isolation harness")
#endif
import Foundation
import Darwin

@main struct IMEEngineChecks {
    static func main() throws {
        let env = ProcessInfo.processInfo.environment
        precondition(env["TACTORA_IME_ROOT"]?.isEmpty == false)
        precondition(IMEPreferences.mode == .light && !IMEPreferences.flypy)
        let custom = "fczt=方寸自定义短语\nfczt=第二条\nxm=Example Project"
        try IMEPreferences.savePhrases(custom)
        let loaded = try IMEPreferences.phraseList()
        precondition(loaded == custom)
        do {
            try IMEPreferences.savePhrases("good=ok\nbad-code=error")
            preconditionFailure("Invalid phrase code accepted")
        } catch IMEPhraseError.invalidLine(2) {}
        let preserved = try IMEPreferences.phraseList()
        precondition(preserved == custom)
        RimeSession.prepare {}
        precondition(RimeSession.isReady)
        let engine = RimeSession()
        func type(_ keys: String) {
            for byte in keys.utf8 { precondition(engine.process(Int(byte))) }
        }
        func check(_ keys: String, _ commit: String) {
            type(keys)
            precondition(engine.snapshot.candidates.first == commit, "Unexpected top candidate for \(keys)")
            precondition(engine.select(0))
            precondition(engine.takeCommit() == commit && engine.snapshot.raw.isEmpty)
            precondition(engine.takeCommit() == nil)
        }

        for mode in IMEMode.allCases {
            IMEPreferences.mode = mode
            IMEPreferences.flypy = false
            engine.switchMode(mode)
            let base = mode == .light ? "ice" : "smart"
            precondition(engine.schema == base)
            check("fczt", "方寸自定义短语")
            check("nihao", "你好")
            check("github", "GitHub")
            check("jintianxiawukaihui", "今天下午开会")
            type("zhongguo")
            let composing = engine.snapshot
            IMEPreferences.flypy = true
            engine.switchMode(mode)
            precondition(engine.schema == base && engine.snapshot.raw == composing.raw)
            precondition(engine.process(0x20) && engine.takeCommit() == "中国")
            check("nihc", "你好")
            check("fczt", "方寸自定义短语")
            check("vsgo", "中国")
            precondition(engine.schema == base + "_flypy")
            precondition(!engine.select(-1) && !engine.select(99))
        }
        let invalid = IMEPreferences.root.appendingPathComponent("bad.gram")
        try Data("error".utf8).write(to: invalid)
        do { try IMEModel.install(invalid); fatalError("Invalid grammar file accepted") }
        catch is URLError {}
        precondition(!IMEModel.isInstalled)
        if let path = env["IME_TEST_GRAM"] {
            try IMEModel.install(URL(fileURLWithPath: path))
            precondition(IMEModel.isInstalled)
            IMEPreferences.flypy = false
            engine.switchMode(.smart)
            precondition(engine.schema == "smart_model")
            check("jintianxiawukaihui", "今天下午开会")
            // Verify the grammar file itself is mapped by octagram, not just
            // that a preference and a schema label changed.
            let listing = Process(), pipe = Pipe()
            listing.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            listing.arguments = ["-nP", "-p", String(getpid())]
            listing.standardOutput = pipe
            try listing.run()
            let files = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            listing.waitUntilExit()
            precondition(files.contains(IMEModel.name), "Grammar model not loaded")
            try IMEModel.remove()
            engine.switchMode(.ai)
            precondition(!IMEModel.isInstalled && engine.schema == "smart")
            check("nihao", "你好")
            print("Octagram model install, mapping, removal and fallback passed")
        }
        print("Rime checks passed in all three modes, full pinyin and Flypy")
    }
}
