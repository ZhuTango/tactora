import AppKit
import Foundation

@main
@MainActor
struct ProxyUIChecks {
    static func main() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try ProxyFiles.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let binaries = URL(fileURLWithPath: CommandLine.arguments[1])
        let engine = ProxyEngine(directory: folder, binaries: binaries)
        let model = ProxyModel(engine: engine)
        let controller = ProxyWindow(model: model)
        let window = controller.window!
        let view = window.contentView!
        func settle() async throws {
            for _ in 0..<200 where model.busy { try await Task.sleep(nanoseconds: 50_000_000) }
            precondition(!model.busy && model.error == nil)
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        func render(_ name: String) async throws {
            try await settle()
            view.layoutSubtreeIfNeeded()
            let size = view.bounds.size
            precondition(size.width >= 670 && size.height >= 510)
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            let data = image.representation(using: .png, properties: [:])!
            precondition(data.count > 6000)
            try data.write(to: URL(fileURLWithPath: ".build/proxy-\(name).png"))
        }

        model.launch()
        try await render("empty")
        precondition(!model.running && !model.system && model.page == 1)
        let url = folder.appendingPathComponent("测试配置.yaml")
        try Data("""
        proxies:
          - { name: 本地节点 A, type: socks5, server: 127.0.0.1, port: 1 }
          - { name: 本地节点 B, type: http, server: 127.0.0.1, port: 2 }
        proxy-groups:
          - { name: 测试分组, type: select, proxies: [本地节点 A, 本地节点 B, DIRECT] }
        rules:
          - DOMAIN-SUFFIX,example.com,DIRECT
          - MATCH,测试分组
        """.utf8).write(to: url)
        model.importFile(url)
        try await render("profiles")
        precondition(!model.running && model.library.current != nil)
        model.start()
        try await settle()
        precondition(model.running && !model.system && model.page == 0)
        model.choose("本地节点 B")
        try await settle()
        precondition(model.group?.selected == "本地节点 B")
        await model.sample()
        try await render("nodes")
        model.setMode("global")
        try await settle()
        precondition(model.group?.name == "GLOBAL" && model.snapshot?.mode == "global")
        model.setMode("rule")
        try await settle()
        model.saveRules("DOMAIN,example.org,REJECT")
        try await settle()
        precondition(model.snapshot?.rules.first == "Domain example.org → REJECT")
        window.setContentSize(NSSize(width: 670, height: 510))
        for page in 1...4 {
            model.page = page
            try await render("small-\(page)")
        }
        let done = await model.shutdown()
        precondition(done && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("config.yaml").path))
        controller.close()
        print("PASS: blank state, profile import, real core, node/mode/rule actions, all five views, minimum size and shutdown")
    }
}
