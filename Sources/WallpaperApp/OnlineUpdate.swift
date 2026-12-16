import AppKit

struct OnlineRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
    }

    let tag_name: String
    let assets: [Asset]

    var version: String { String(tag_name.dropFirst()) }

    func isNewer(than installed: String) throws -> Bool {
        func components(_ value: String) throws -> [UInt] {
            let parts = value.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3 else { throw URLError(.cannotParseResponse) }
            return try parts.map {
                guard !$0.isEmpty, $0.allSatisfy({ $0.isASCII && $0.isNumber }), let number = UInt($0)
                else { throw URLError(.cannotParseResponse) }
                return number
            }
        }
        guard tag_name.first == "v" else { throw URLError(.cannotParseResponse) }
        return try components(installed).lexicographicallyPrecedes(components(version))
    }

    func downloadURL(architecture: String) -> URL? {
        let filename = "Tactora-\(version)-\(architecture).zip"
        let expected = "https://github.com/ZhuTango/tactora/releases/download/\(tag_name)/\(filename)"
        return assets.first { $0.name == filename && $0.browser_download_url.absoluteString == expected }?.browser_download_url
    }

    static func latest() async throws -> Self {
        let endpoint = URL(string: "https://api.github.com/repos/ZhuTango/tactora/releases/latest")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Tactora-Update-Check", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

@MainActor
final class OnlineUpdate {
    private var checking = false
    private func t(_ zh: String, _ en: String) -> String { AppLanguage.english ? en : zh }

    func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        NSApp.activate(ignoringOtherApps: true)
        // A non-modal status panel keeps the menu bar app responsive during the request.
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 80),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = t("正在检查更新…", "Checking for Updates…")
        let label = NSTextField(labelWithString: t("正在连接 GitHub Releases。", "Connecting to GitHub Releases."))
        label.frame.origin = NSPoint(x: 24, y: 32)
        panel.contentView?.addSubview(label)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        var destination: URL?
        do {
            let release = try await OnlineRelease.latest()
            if try release.isNewer(than: installed) {
                #if arch(arm64)
                let architecture = "arm64"
                #else
                let architecture = "x86_64"
                #endif
                destination = release.downloadURL(architecture: architecture)
                alert.messageText = t("发现新版方寸 \(release.version)", "Tactora \(release.version) is available")
                if destination != nil {
                    alert.informativeText = t("当前版本为 \(installed)。点击下载后，安装包将通过默认浏览器下载。",
                                              "You have \(installed). Your default browser will download the update.")
                    alert.addButton(withTitle: t("下载新版", "Download Update"))
                } else {
                    destination = URL(string: "https://github.com/ZhuTango/tactora/releases/latest")
                    alert.informativeText = t("该版本没有适用于本机的安装包。", "This release has no package for this Mac.")
                    alert.addButton(withTitle: t("查看发布说明", "View Release Notes"))
                }
                alert.addButton(withTitle: t("稍后", "Later"))
            } else {
                alert.messageText = t("无需更新", "You’re up to date")
                alert.informativeText = t("当前版本 \(installed)，最新公开版本 \(release.version)。",
                                          "Installed version: \(installed). Latest public release: \(release.version).")
            }
        } catch {
            alert.messageText = t("检查更新失败", "Couldn’t check for updates")
            alert.informativeText = error.localizedDescription
        }
        panel.orderOut(nil)
        if alert.runModal() == .alertFirstButtonReturn, let destination, !NSWorkspace.shared.open(destination) {
            let failure = NSAlert()
            failure.messageText = t("无法打开默认浏览器", "Couldn’t open your default browser")
            failure.informativeText = destination.absoluteString
            failure.runModal()
        }
    }
}
