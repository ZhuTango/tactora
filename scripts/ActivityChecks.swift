import SwiftUI

@main struct ActivityChecks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let links = ActivityModel()
        var requested: [String] = []
        links.showProxyTraffic = { requested.append($0) }
        links.showProxy = { requested.append("*") }
        links.openTraffic(for: "  示例 Browser ")
        links.openTraffic(for: "")
        precondition(requested == ["示例 Browser", "*"])
        links.tab = .ports
        var exampleFlow = ActivitySample()
        exampleFlow.hardware.flows["示例 Browser"] = ActivityFlow()
        links.receive(exampleFlow)
        for english in [false, true] {
            let host = NSHostingController(rootView: ActivityDashboard(model: links, english: english))
            let size = host.sizeThatFits(in: NSSize(width: 790, height: 510))
            precondition(size.width <= 790, "application links overflow the network page")
        }
        print("PASS monitor application link, fallback and bilingual network layouts")
        if CommandLine.arguments.contains("--proxy-only") { return }
        precondition(ActivitySampler.groupPath("/A.app/Contents/Helpers/B.app/Contents/MacOS/B") == "/A.app")
        precondition(ActivitySampler.groupPath("/usr/bin/tool") == "/usr/bin/tool")
        var footprint: UInt64 = 0x11df2b000
        footprint.addIfValid(ActivitySampler.footprint(0xfffffffffffff000))
        precondition(footprint == 0x11df2b000)
        footprint.addIfValid(.max)
        precondition(footprint == 0x11df2b000 && ActivitySampler.footprint(4096) == 4096)
        precondition(ActivitySampler.delta(.max, 20) == 0 && ActivitySampler.delta(10, 20) == 0 && ActivitySampler.delta(21, 20) == 1)
        let rows = ListeningPort.parse("p11\nf3\nn*:8000\nf4\nn*:8000\np22\nn[::1]:80")
        precondition(rows.map(\.port) == [80, 8000] && rows.last?.pid == 11)
        let testDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: testDir) }
        let archive = ActivityArchive(directory: testDir)
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        var example = ActivitySample(cpu: 0.4, memory: 0.5, free: 12_000_000_000, capacity: 200_000_000_000)
        example.groups = [ActivityGroup(id: "/private/example", name: "Browser", cpu: 4, written: 200)]
        let first = await archive.record(example, now: base)
        precondition(first.0.count == 1 && !first.1 && ActivityDiagnosis(sample: example, records: first.0).lowSpace)
        example.cpu = 0.8
        let second = await archive.record(example, now: base.addingTimeInterval(62))
        precondition(second.0.first?.writes["Browser"] == 400 && second.0.first?.cpu == 0.8)
        let restored = ActivityArchive(directory: testDir)
        let more = await restored.record(example, now: base.addingTimeInterval(300))
        precondition(more.0.count == 2 && ActivityDiagnosis(sample: example, records: more.0).writes.first?.bytes == 600)
        let expired = await restored.record(example, now: base.addingTimeInterval(86500))
        precondition(expired.0.count == 2 && expired.0.first?.date == base.addingTimeInterval(300))
        let previousHours = await restored.previousHours()
        precondition(previousHours.count == 1 && previousHours[0].leader == nil && previousHours[0].writes["total"] == 400)
        let far = await restored.record(example,now:base.addingTimeInterval(32*86400))
        let old = await restored.previousHours()
        precondition(!far.1 && old.isEmpty)
        var probe = HardwareProbe()
        let networkGroup = [ActivityGroup(id:"test",name:"Test",pids:[123])]
        _ = probe.network("test.123,10,20,",groups:networkGroup,now:1)
        let measured = probe.network("test.123,210,220,\ntcp4 local<->remote,210,220,36.0 ms,",groups:networkGroup,now:3)
        precondition(measured["Test"]?.down == 100 && measured["Test"]?.sent == 200)
        let blockers = HardwareProbe.blockers("pid 12(App): [0xabc] 01:02:03 NoIdleSleepAssertion named: test")
        precondition(blockers["App"] == 3723)
        let devices = HardwareProbe.accessories(Data(#"{"SPBluetoothDataType":[{"device_connected":[{"Test":{"device_batteryLevelMain":"19%"}}]}]}"#.utf8))
        precondition(devices["Test"] == 19)
        var rules = MonitorEvaluator(), settings = MonitorPreferences()
        precondition(settings.showMenu && settings.bar == [.cpu])
        precondition(MonitorTile.cpu.compact(example, en:false) == "CPU 80%")
        precondition(settings.twoLines && MonitorTile.cpu.menuRows(example, en:false) == ("CPU", "80%"))
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as! [String: Any]
        legacy["twoLines"] = false
        let migrated = try JSONDecoder().decode(MonitorPreferences.self, from: JSONSerialization.data(withJSONObject: legacy))
        precondition(migrated.twoLines && migrated.bar == [.cpu])
        let cards = settings.tiles
        for tile in [MonitorTile.cpu, .memory, .network, .disk] { settings.setMenuTile(tile, visible: true) }
        precondition(settings.bar == [.cpu, .memory, .network])
        settings.shiftMenuTile(.cpu, by: -1)
        settings.shiftMenuTile(.network, by: 1)
        settings.shiftMenuTile(.memory, by: -1)
        settings.setMenuTile(.network, visible: false)
        settings.setMenuTile(.gpu, visible: true)
        let ordered = try JSONDecoder().decode(MonitorPreferences.self, from: JSONEncoder().encode(settings))
        precondition(ordered.bar == [.memory, .cpu, .gpu] && ordered.tiles == cards)
        settings.twoLines = false
        settings.bar = []
        let iconOnly = try JSONDecoder().decode(MonitorPreferences.self, from: JSONEncoder().encode(settings))
        precondition(iconOnly.bar.isEmpty && !iconOnly.twoLines)
        settings.banners = true
        settings.disabled = [.disk]
        example.hardware.devices = devices
        example.cpu = 0.95
        for n in 0...10 {
            example.groups[0].memory = UInt64(n) * 150 * 1048576
            let findings = rules.evaluate(example,records:[],prefs:settings,now:base.addingTimeInterval(Double(n*60)))
            precondition(!findings.contains { $0.rule == .disk })
            precondition(findings.contains { $0.rule == .cpu } == (n >= 3))
            if n == 10 { precondition(findings.contains { $0.rule == .growth }) }
            if n == 0 {
                precondition(rules.nextBanner(findings,prefs:settings,now:base)?.rule == .peripheral)
                precondition(rules.nextBanner(findings,prefs:settings,now:base) == nil)
            }
        }
        settings.mutedUntil = base.addingTimeInterval(8000)
        precondition(rules.nextBanner([.init(rule:.cpu,detail:"test")],prefs:settings,now:base) == nil)
        let quota = CodexReading.parse(Data(#"{"timestamp":"2026-12-14T03:30:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":25,"window_minutes":300,"resets_at":2000000000}}}}"#.utf8),project:nil,now:base)
        precondition(quota?.limits.first?.used == 25)
        let cleared = await restored.clear()
        precondition(cleared && !FileManager.default.fileExists(atPath: testDir.path))
        let tasks = DevelopmentTask.collect([
            1: .init(pid: 1, parent: 0, tool: "codex", memory: 1, cpu: 1),
            2: .init(pid: 2, parent: 1, tool: "node", memory: 2, cpu: 3),
            3: .init(pid: 3, parent: 2, tool: "helper", memory: 4, cpu: 6),
            4: .init(pid: 4, parent: 0, tool: "node", memory: 7, cpu: 1)
        ], ports: [.init(pid: 3, address: "*:4567")], cwd: { _ in "/project" })
        precondition(tasks.count == 2 && tasks[0].memory == 7 && tasks[0].cpu == 10 && tasks[0].ports == [4567])
        precondition(tasks[0].folders["/project"]?.memory == 7)
        let nested = DevelopmentTask.collect([
            10: .init(pid: 10, parent: 0, tool: "codex", memory: 4, cpu: 1),
            11: .init(pid: 11, parent: 10, tool: "shell", memory: 1, cpu: 1),
            12: .init(pid: 12, parent: 11, tool: "helper", memory: 2, cpu: 1)
        ], ports: [], cwd: { $0 == 11 ? "/workspace/project" : nil })
        precondition(nested.first?.folders["/workspace/project"]?.count == 2)
        let live = ActivityArchive(directory: testDir)
        let sampler = ActivitySampler(), model = ActivityModel()
        for _ in 0..<65 { model.receive(ActivitySample()) }
        precondition(model.history.count == 60)
        model.history = []
        let preview = CommandLine.arguments.contains("--preview")
        for _ in 0..<(preview ? 8 : 2) {
            let measurement = await sampler.sample(includePorts: true, development: true)
            model.records = await live.record(measurement).0
            model.receive(measurement)
            try await Task.sleep(for: .milliseconds(650))
        }
        let sample = model.latest
        precondition((0...1).contains(sample.cpu ?? -1) && (0...1).contains(sample.memory ?? -1))
        precondition(sample.groups.contains { $0.pids.contains(getpid()) })
        precondition(model.history.first!.groups.isEmpty)
        print("Agents:", sample.tasks.filter(\.agent).count, "Projects:", sample.tasks.filter { !$0.agent }.count, "Power:", sample.thermal.watts ?? -1, "Temperature:", sample.thermal.temperature ?? -1)
        if let index = CommandLine.arguments.firstIndex(of: "--test-fixture") {
            let fixture = URL(fileURLWithPath: CommandLine.arguments[index+1]).standardizedFileURL
            precondition(fixture.lastPathComponent == "LaunchFixture.app")
            let options = NSWorkspace.OpenConfiguration()
            options.createsNewApplicationInstance = true
            options.activates = false
            let app = try await NSWorkspace.shared.openApplication(at: fixture, configuration: options)
            precondition(app.bundleIdentifier == "local.tango.tactora.launch-check")
            try await Task.sleep(for: .seconds(1.4))
            let liveSample = await sampler.sample(includePorts: false)
            let candidates = ActivityQuitTarget.targets(liveSample.groups)
            let target = candidates[fixture.path]!.first { $0.id == app.processIdentifier }!
            precondition(ActivityQuitTarget(app, group: ActivityGroup(id: fixture.path, name: "wrong", pids: [1])) == nil)
            let result = await target.forceQuit()
            precondition(result == .exited && app.isTerminated)
            let secondTry = await target.forceQuit()
            precondition(secondTry == .changed)
            print("PASS isolated app force quit, wrong PID rejection and stale instance protection")
        }
        print("GPU",sample.hardware.gpu ?? -1,"battery",sample.hardware.battery?.percent ?? -1,"devices",sample.hardware.devices.count,"sleep",sample.hardware.awake.count,"net",sample.hardware.flows.count,"RTT",sample.hardware.latency ?? -1,"swap",sample.hardware.swap ?? 0)
        if preview {
            if CommandLine.arguments.contains("--local-history") {
                let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tactora/Activity")
                model.records = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "json" }.compactMap { try? JSONDecoder().decode(ActivityRecord.self, from: Data(contentsOf: $0)) }
                    .sorted { $0.date < $1.date }
            }
            var evaluator = MonitorEvaluator()
            model.findings = evaluator.evaluate(sample,records:model.records,prefs:model.preferences,now:Date())
            let originalPreferences = model.preferences
            for page in -1...4 {
                let english = page == 4
                if english { model.preferences.bar = [.awake, .bluetooth, .fans] }
                if page == 0 { model.preferences.bar = [.cpu, .memory, .network] }
                model.settingsPage = english ? 0 : max(page,0)
                let root = page == -1 ? AnyView(MonitorQuickPanel(model:model,english:false).frame(width:448,height:718)) : AnyView(MonitorSettings(model:model,english:english))
                let view = NSHostingView(rootView:root)
                let panel = NSWindow(contentRect:NSRect(x:0,y:0,width:448,height:718),styleMask:[.titled],backing:.buffered,defer:false)
                panel.appearance = NSAppearance(named:english ? .aqua : .darkAqua)
                panel.contentView = view
                panel.setContentSize(page == -1 ? NSSize(width:448,height:718) : NSSize(width:510,height:540))
                panel.orderBack(nil)
                try await Task.sleep(for:.milliseconds(350))
                let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
                view.cacheDisplay(in:view.bounds,to:bitmap)
                try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/activity-panel\(page).png"))
                panel.orderOut(nil)
            }
            model.preferences = originalPreferences
            for (index, tab) in (ActivityTab.allCases + ActivityTab.allCases).enumerated() {
                let english = index >= ActivityTab.allCases.count
                let name = (english ? "en-" : "") + String(describing: tab)
                model.tab = tab
                let view = NSHostingView(rootView: ActivityDashboard(model: model, english: english))
                let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
                panel.appearance = NSAppearance(named: english ? .aqua : .darkAqua)
                panel.contentView = view
                panel.setContentSize(english ? NSSize(width: 790, height: 510) : NSSize(width: 860, height: 620))
                panel.orderBack(nil)
                try await Task.sleep(for: .milliseconds(350))
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/activity-\(name).png"))
                panel.orderOut(nil)
            }
        }
        print("PASS activity sampling, grouping, history and listener parsing")
    }
}
