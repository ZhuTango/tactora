import SwiftUI

@main struct ReviewChecks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let model = ActivityModel()
        let base = Date().addingTimeInterval(-120)
        let mib: UInt64 = 1024 * 1024
        let example = DevelopmentTask(id: "/example", name: "Demo", directory: "/example", agent: false,
                                      pids: [123], memory: 200 * mib, cpu: 12, ports: [3000])
        var agent = DevelopmentTask(id: "agent-1", name: "Codex", directory: "/example", agent: true)
        agent.folders["/example"] = .init(count: 1, cpu: 99, memory: 50 * mib, ports: [3001])
        let sampleProjects = [agent, example]
        var services = ActivitySample()
        services.ports = [.init(pid: 1, address: "*:3000"), .init(pid: 2, address: "*:3001")]
        services.listenerDirectories = [1:"/example", 2:"/example"]
        services.processNames = [1:"node", 2:"node"]
        precondition(services.repeatedServices.count == 1)
        services.listenerDirectories[2] = "/other/example"
        precondition(services.repeatedServices.isEmpty)
        let load = ProjectLoad.grouped(sampleProjects)
        precondition(load.count == 1 && load[0].cpu == 111 && load[0].memory == 250 * mib && load[0].agents == 1 && load[0].ports == [3000,3001])
        for tick in stride(from: 0, through: 120, by: 2) {
            let date = base.addingTimeInterval(Double(tick))
            let early = tick <= 60
            var s = ActivitySample(cpu: early ? 0.92 : 0.25, memory: 0.72, pressure: early ? 2 : 1)
            s.thermal.temperature = early ? 81 : 63
            s.groups = [ActivityGroup(id: "/example", name: "Demo", pids: [123], memory: UInt64(300 + tick) * mib, cpu: early ? 256 : 18)]
            s.tasks = sampleProjects
            s.births = [123: 400]
            s.ports = [.init(pid: 123, address:"*:3000")]
            s.listenerDirectories = [123: "/example"]
            s.swapPages = UInt64(tick) * 4
            s.hardware.swap = mib * 850
            model.receive(s, now: date)
            if tick == 60 { model.review.observe("Demo", now: date) }
        }
        let pair = model.review.comparison!
        precondition(!model.review.watching && pair.usable && pair.first.points.count == 30)
        precondition(pair.first.peak?.leader == "Demo" && pair.first.pressure == 2 && pair.second.pressure == 1)
        precondition(pair.second.growth?.1 == 58 * mib && pair.second.swapRate == Double(vm_kernel_page_size) * 4)
        precondition(model.history.dropLast().allSatisfy { $0.births.isEmpty && $0.listenerDirectories.isEmpty && $0.tasks.isEmpty })
        model.review.mark(base.addingTimeInterval(120))
        model.review.recover(base.addingTimeInterval(130))
        precondition(model.review.recovered != nil)
        var buffer = model.review
        let start = Date()
        for i in 1...10000 { buffer.receive(model.latest, now: start.addingTimeInterval(Double(i))) }
        precondition(buffer.points.count == 100 && buffer.incident?.first.peak?.leader == "Demo")
        buffer.observe(nil, now: start.addingTimeInterval(10000))
        buffer.receive(model.latest, now: start.addingTimeInterval(10100))
        precondition(buffer.comparison?.usable == false)
        buffer.receive(model.latest, now: base)
        precondition(buffer.points.count == 1 && buffer.incident == nil && buffer.comparison == nil)
        let baseline = (0...12).map { ActivityRecord(date: start.addingTimeInterval(Double($0 - 12) * 300), cpu: $0 == 12 ? 0.86 : 0.32) }
        precondition(ReviewBaseline(baseline, now: start)?.elevated == true)
        precondition(ReviewBaseline(baseline, now: start.addingTimeInterval(900)) == nil)
        precondition(ReviewBaseline(Array(baseline.suffix(8)), now: start) == nil)
        for (q, expected) in [("卡顿", MonitorQuestion.lag), ("Mac 太热", .heat), ("Why is RAM high?", .memory),
                             ("还能跑模型吗", .model), ("项目", .project), ("?", .unknown)] {
            precondition(MonitorQuestion.classify(q) == expected)
        }
        if CommandLine.arguments.contains("--intent") {
            let result = await MonitorIntent.resolve("Why is my Mac so hot?")
            print("Local question result", result.0, "on-device model", result.1)
            precondition(result.0 == .heat)
        }
        if CommandLine.arguments.contains("--preview") {
            for language in [false,true] {
                let size = NSSize(width: 790, height: 510)
                let panel = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
                let view = NSHostingView(rootView: ActivityDashboard(model: model, english: language))
                panel.appearance = NSAppearance(named: language ? .aqua : .darkAqua)
                panel.contentView = view
                panel.setContentSize(size)
                panel.orderBack(nil)
                for i in 0..<10 {
                    switch i {
                    case 0...3: model.tab = .review; model.reviewMode = ReviewMode(rawValue: i)!
                    case 4...6: model.tab = .development; model.projectPage = i-4
                    case 7: model.tab = .ports; model.networkMode = 1; model.query = ":3000"
                    case 8: model.tab = .apps; model.query = ""
                    default: model.tab = .overview
                    }
                    try await Task.sleep(for: .milliseconds(230))
                    precondition(view.bounds.width <= size.width + 1 && view.bounds.height <= size.height + 1)
                    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    let name = ".build/monitor-" + (language ? "en" : "zh") + "-\(i).png"
                    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name))
                }
                panel.orderOut(nil)
            }
            print("PASS 20 minimum-size review/project/port/app/overview renders")
        }
        model.recording = false
        model.review = ActivityReview()
        model.receive(model.latest)
        precondition(model.review.points.isEmpty)
        if CommandLine.arguments.contains("--windows") {
            // Use the standalone check process's volatile defaults. Never touch installed settings or history.
            let defaults = UserDefaults.standard
            var prefs = MonitorPreferences()
            prefs.showMenu = false
            let domain = UserDefaults.argumentDomain
            let original = defaults.volatileDomain(forName: domain)
            defaults.setVolatileDomain(["activity.recording": false, MonitorPreferences.key: try JSONEncoder().encode(prefs)], forName: domain)
            defer { defaults.setVolatileDomain(original, forName: domain) }
            let controller = ActivityWindow()
            controller.configurePanel { nil }
            controller.start()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sleep")
            process.arguments = ["6"]
            try process.run()
            let processID = process.processIdentifier
            controller.showReview(.tasks)
            guard let window = NSApp.windows.first(where: { $0.delegate === controller && $0.isVisible }),
                  let host = window.contentView as? NSHostingView<ActivityDashboard> else { fatalError("Dashboard missing") }
            let dashboard = host.rootView.model
            precondition(!dashboard.recording && !dashboard.preferences.codex)
            precondition(dashboard.tab == .review && dashboard.reviewMode == .tasks)
            dashboard.watch.start(pid: processID, name: "Test", expectedStart: WatchProcess.read(processID)?.key.started)
            guard let task = dashboard.watch.active.first else { fatalError("Missing test watch") }
            dashboard.watch.setAwake(task.id, enabled: true)
            precondition(dashboard.watch.active.first?.awakeUntil != nil)
            try await Task.sleep(for: .milliseconds(300))
            window.close()
            precondition(!window.isVisible && dashboard.watch.activeCount == 1)
            for _ in 0..<60 {
                if dashboard.watch.activeCount == 0 { break }
                try await Task.sleep(for: .milliseconds(200))
            }
            precondition(!process.isRunning && dashboard.watch.activeCount == 0)
            precondition(dashboard.watch.reports.first?.awakeUntil == nil && dashboard.watch.reports.first?.samples ?? 0 >= 2)
            for n in 0..<4 {
                controller.showProjects(n % 3)
                precondition(dashboard.projectPage == n % 3 && dashboard.tab == .development)
                controller.findPort(3000)
                precondition(dashboard.query == ":3000" && dashboard.networkMode == 1 && dashboard.tab == .ports)
                controller.showReview(.question)
                precondition(dashboard.query.isEmpty && dashboard.tab == .review && dashboard.reviewMode == .question)
                try await Task.sleep(for: .milliseconds(230))
                let open = NSApp.windows.filter { $0.contentView is NSHostingView<ActivityDashboard> && $0.isVisible }
                precondition(open.count == 1)
                open[0].close()
                precondition(dashboard.tab == .overview && dashboard.review.points.isEmpty)
            }
            controller.stopWatching()
            print("PASS dashboard lifecycle, closed-window tracking and task assertion release, four reopen cycles, port and project routes")
        }
        if CommandLine.arguments.contains("--live") {
            let sampler = ActivitySampler()
            var live = ActivityReview()
            let began = Date()
            repeat {
                let now = Date()
                if !live.watching, live.comparison == nil, now.timeIntervalSince(began) >= 60 {
                    live.observe("Mac", now: now)
                }
                let sample = await sampler.sample(includePorts: false, networkEnabled: false)
                live.receive(sample, now: now)
                if live.comparison != nil { break }
                try await Task.sleep(for: .seconds(2))
            } while Date().timeIntervalSince(began) < 145
            guard let result = live.comparison else { fatalError("Timed out waiting for observation") }
            print("Live windows",result.first.points.count, result.second.points.count, "continuous", result.usable)
            precondition(result.usable && result.second.swapRate != nil)
        }
        print("PASS bounded 10k samples, swap, app growth, before/after, coverage gaps, clock reset, history off, baseline, projects and questions")
    }
}
