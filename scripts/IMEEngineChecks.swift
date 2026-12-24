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
        let custom = "fczt=方寸自定义短语\nfczt=第二条\nxm=Example Project\ntest_feature\nwanan=自定义晚安"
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

        // Walk the same composition at every page size, including short
        // final pages in reverse.
        func pages(size: Int) -> [String] {
            engine.pageSize = size
            var all: [String] = []
            var page = 0
            repeat {
                let state = engine.snapshot
                precondition(state.page == page && state.highlighted == 0)
                precondition(!state.candidates.isEmpty && state.candidates.count <= size)
                precondition(state.isLastPage || state.candidates.count == size)
                all += state.candidates
                if state.isLastPage { break }
                precondition(engine.process(0xff56))
                page += 1
            } while true
            precondition(!engine.process(0xff56) && !engine.select(engine.snapshot.candidates.count))
            while page > 0 {
                precondition(engine.process(0xff55))
                page -= 1
                precondition(engine.snapshot.candidates == Array(all[(page * size)..<((page + 1) * size)]))
            }
            precondition(!engine.process(0xff55))
            return all
        }

        func checkPages() {
            type("ni")
            let native = pages(size: 5)
            precondition(native.count >= 18)
            for size in 3...9 { precondition(pages(size: size) == native) }
            engine.highlight(8)
            precondition(engine.process(0xff56) && engine.snapshot.commitPreview == native[17])
            engine.pageSize = 4
            precondition(engine.snapshot.page == 4 && engine.snapshot.highlighted == 1)
            precondition(engine.process(0x20) && engine.takeCommit() == native[17])
            engine.pageSize = 9
            for index in 0..<9 {
                type("ni")
                precondition(engine.process(0xff56))
                let expected = engine.snapshot.candidates[index]
                precondition(engine.select(index) && engine.takeCommit() == expected)
            }
            engine.pageSize = 5
        }

        func checkSymbols(commit: Bool) {
            if !IMEPreferences.flypy {
                type("wanan")
                let custom = engine.snapshot.candidates
                precondition(custom.first == "自定义晚安" && !custom.contains("🌙"))
                engine.clear()
                // 机器人 comes from the bundled OpenCC emoji table.
                type("jiqiren")
                let robot = engine.snapshot.candidates
                precondition(robot.first == "机器人" && robot[2] == "🤖", "Missing OpenCC suggestion")
                engine.clear()
            }
            type("haha")
            let all = pages(size: 5)
            precondition(all.prefix(2).contains("哈哈") && all[2] == "😂", "Emoji must start at #3")
            precondition(all[3] == "🤣" && Set(all[2...4]).count == 3)
            precondition(all[5] == "haha" && all.filter { $0 == "haha" }.count == 1)
            for size in 3...9 { precondition(pages(size: size) == all) }

            // Resizing can push the highlighted emoji onto a different page.
            engine.highlight(3)
            engine.pageSize = 3
            precondition(engine.snapshot.page == 1 && engine.snapshot.highlighted == 0)
            precondition(engine.snapshot.commitPreview == "🤣")
            engine.clear()
            precondition(engine.takeCommit() == nil && engine.snapshot.raw.isEmpty)
            guard commit else { engine.pageSize = 5; return }
            type("haha")
            precondition(engine.process(0xff56) && engine.snapshot.commitPreview == "🤣")
            precondition(engine.process(0x20) && engine.takeCommit() == "🤣")
            precondition(engine.takeCommit() == nil && engine.snapshot.raw.isEmpty)

            // The displaced native candidate must still commit on page two.
            type("haha")
            precondition(engine.snapshot.candidates.prefix(2).elementsEqual(all.prefix(2)))
            precondition(engine.process(0xff56) && engine.select(2))
            precondition(engine.takeCommit() == "haha" && engine.takeCommit() == nil)
            engine.pageSize = 5
            type(IMEPreferences.flypy ? "jmtz" : "jiantou")
            let arrows = engine.snapshot.candidates
            precondition(arrows[2] == "→" && arrows.dropFirst(3).contains("←"))
            precondition(engine.select(2) && engine.takeCommit() == "→")
            precondition(engine.takeCommit() == nil && engine.snapshot.raw.isEmpty)
        }

        // Match complete keystroke streams against a clean public dictionary;
        // no personal history or results learned on the preceding schema.
        func checkPlus() {
            engine.configure(options: IMEOptions(), privateMode: true)
            precondition(engine.error == nil)
            let cases = [
                ("api", "API"), ("apiwendang", "API文档"), ("gaixiaapi", "改下API"),
                ("bangwocheckyixia", "帮我check一下"), ("bangworeviewyixia", "帮我review一下"),
                ("githubdizhi", "GitHub地址"), ("okr", "OKR"), ("okrwendang", "OKR文档"),
                ("aimoxing", "AI模型"), ("uisheji", "UI设计"), ("kanxiapr", "看下PR"), ("woaini", "我爱你"),
                ("mingchao", "鸣潮"), ("changli", "长离"), ("mingchaochangli", "鸣潮长离"),
                ("mingchaojinxi", "鸣潮今汐"), ("fangcunshurufa", "方寸输入法"),
                ("xuqiupingshen", "需求评审"), ("shijianfenxi", "事件分析"),
                ("damoxing", "大模型"), ("guangquan", "光圈"), ("shujuku", "数据库"),
                ("jintainxiawukaihui", "今天下午开会"), ("jintinxiawukaihui", "今天下午开会"),
                ("jinttianxiawukaihui", "今天下午开会"), ("jintianxaiwukaihui", "今天下午开会"),
                ("nihaao", "你好"), ("nihoa", "你好"), ("zaoshagnhao", "早上好"),
                ("jtxwkh", "今天下午开会"), ("mtswkh", "明天上午开会"),
                ("sf", "是否"), ("codex", "Codex"), ("gitlab", "GitLab"), ("okk", "okk"),
                ("shushu", "叔叔"), ("huaping", "花瓶"), ("kaixin", "开心"),
                ("zhongguor", "中国人"), ("jintianxiawukaihui", "今天下午开会")
            ]
            var timings = [Double]()
            for (code, expected) in cases {
                for byte in code.utf8 {
                    let start = CFAbsoluteTimeGetCurrent()
                    precondition(engine.process(Int(byte)))
                    _ = engine.snapshot
                    timings.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
                }
                let result = engine.snapshot
                precondition(result.candidates.first == expected,
                             "\(engine.schema) \(code) expected \(expected), got \(result.candidates)")
                precondition(engine.process(0x20) && engine.takeCommit() == expected,
                             "Space commit disagrees with first candidate in \(code)")
                precondition(engine.takeCommit() == nil && engine.snapshot.raw.isEmpty)
            }
            timings.sort()
            print(String(format: "%@ private: %d/%d first choices + space; %d keys, P50 %.2f P95 %.2f ms",
                         engine.schema, cases.count, cases.count, timings.count,
                         timings[timings.count / 2], timings[timings.count * 95 / 100]))
            precondition(ChoiceHistory.shared.ranked("pinyin:apiwendang").isEmpty)
            type("ai")
            precondition(engine.snapshot.candidates.first != "AI" && engine.snapshot.candidates.contains("AI"))
            engine.clear()
            type("cod")
            precondition(engine.snapshot.candidates.contains("Codex"))
            engine.clear()
            type("fczt")
            precondition(!engine.snapshot.candidates.contains("方寸自定义短语"))
            engine.clear()

            var config = IMEOptions()
            config.fuzzy = ["n-l", "z-zh"]
            engine.configure(options: config, privateMode: true)
            for (code, expected) in [("lihao", "你好"), ("zongguo", "中国")] {
                type(code)
                precondition(engine.snapshot.candidates.contains(expected))
                engine.clear()
            }
            config.packs.remove("game")
            config.mixed = false
            config.correction = false
            config.dynamicPhrases = false
            config.abbreviation = false
            engine.configure(options: config, privateMode: true)
            for (code, word) in [("mingchao", "鸣潮"), ("apiwendang", "API文档"),
                                 ("jintainxiawukaihui", "今天下午开会")] {
                type(code)
                precondition(engine.snapshot.candidates.first != word)
                engine.clear()
            }
            engine.configure(options: IMEOptions(), privateMode: false)
            precondition(engine.error == nil)
            for code in ["rq", "sj"] {
                type(code)
                let dynamic = engine.snapshot.candidates[1]
                precondition(dynamic.contains(code == "rq" ? "-" : ":") && engine.ruleKey(1) == nil)
                precondition(engine.select(1) && engine.takeCommit() == dynamic)
                precondition(ChoiceHistory.shared.ranked("pinyin:" + code).isEmpty)
            }
            type("niho")
            precondition(engine.moveCaret(-1))
            type("a")
            precondition(engine.snapshot.raw == "nihao" && engine.snapshot.caret == 4)
            precondition(engine.process(0xff08) && engine.snapshot.raw == "niho" && engine.snapshot.caret == 3)
            type("a")
            precondition(engine.moveCaret(-1) && engine.process(0xffff) && engine.snapshot.raw == "niho")
            type("a")
            precondition(engine.process(0x20) && engine.takeCommit() == "你好" && engine.snapshot.caret == nil)
        }

        func checkManagement() {
            let history = ChoiceHistory.shared
            let key = "pinyin:ni"
            type("ni")
            let all = pages(size: 5)
            let deep = all[15]
            precondition(engine.ruleKey(0) == key)
            precondition(history.setRule("hide", spelling: key, word: deep))
            engine.refreshCandidates()
            precondition(pages(size: 5) == all.filter { $0 != deep })
            precondition(history.setRule("", spelling: key, word: deep))
            precondition(history.setRule("lower", spelling: key, word: all[0]))
            engine.refreshCandidates()
            precondition(engine.snapshot.candidates.first == all[1])
            precondition(history.setRule("", spelling: key, word: all[0]))
            precondition(history.setRule("pin", spelling: key, word: deep))
            engine.refreshCandidates()
            let pinned = pages(size: 5)
            precondition(pinned[0] == deep && pinned.count == all.count && Set(pinned) == Set(all))
            precondition(history.setRule("", spelling: key, word: deep))
            engine.clear()

            let customKey = "pinyin:ninhao"
            history.record("临时测试短语", spelling: customKey, nativeIndex: 12, corrected: true)
            type("ninhao")
            precondition(engine.snapshot.candidates.first == "临时测试短语")
            precondition(history.setRule("pin", spelling: customKey, word: "自定义置顶"))
            engine.refreshCandidates()
            precondition(engine.snapshot.candidates.first == "自定义置顶")
            engine.configure(options: IMEOptions(), privateMode: true)
            precondition(engine.snapshot.raw == "ninhao" && engine.ruleKey(0) == nil)
            precondition(!engine.snapshot.candidates.contains("自定义置顶"))
            precondition(!engine.snapshot.candidates.contains("临时测试短语"))
            engine.configure(options: IMEOptions(), privateMode: false)
            precondition(engine.process(44) && engine.takeCommit() == "自定义置顶，")
            precondition(history.setRule("", spelling: customKey, word: "自定义置顶"))

            type("haha")
            let symbolKey = "symbols:pinyin:haha"
            precondition(engine.ruleKey(2) == symbolKey)
            let emoji = engine.snapshot.candidates[3]
            precondition(history.setRule("pin", spelling: symbolKey, word: emoji))
            engine.refreshCandidates()
            precondition(engine.snapshot.candidates[2] == emoji)
            precondition(history.setRule("hide", spelling: symbolKey, word: emoji))
            engine.refreshCandidates()
            precondition(!engine.snapshot.candidates.contains(emoji))
            precondition(history.setRule("", spelling: symbolKey, word: emoji))
            engine.clear()

            type("d")
            guard let desired = engine.snapshot.candidates.firstIndex(of: "的") else {
                preconditionFailure("Missing 的 for d")
            }
            precondition(engine.select(desired) && engine.takeCommit() == "的")
            precondition(history.ranked("pinyin:d").first?.word == "的")
            check("d", "的")
            print("Private-mode isolation, caret editing, custom ranking and symbol rules passed")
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
            if mode != .ai { checkPlus() }
            checkPages()
            checkSymbols(commit: mode == IMEMode.allCases.last)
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
            checkSymbols(commit: mode == IMEMode.allCases.last)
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
            checkPlus()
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
        IMEPreferences.flypy = false
        engine.switchMode(.smart)
        checkManagement()
        print("Rime checks passed in all three modes, full pinyin and Flypy")
    }
}
