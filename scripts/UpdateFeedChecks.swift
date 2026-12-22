import CryptoKit
import Foundation

@main
struct UpdateFeedChecks {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sha = String(repeating: "3", count: 64)
        let file = "Tactora-1.10.0-arm64.zip"
        let url = URL(string: "https://github.com/ZhuTango/tactora/releases/download/v1.10.0/" + file)!
        func release(_ link: URL, tag: String = "v1.10.0", digest: String? = nil) -> OnlineRelease {
            OnlineRelease(tag_name: tag, assets: [.init(name: file, browser_download_url: link, digest: digest)])
        }
        let good = release(url, digest: "sha256:" + sha)
        let offer = try good.offer(architecture: "arm64")
        precondition(offer?.archive == url && offer?.sha256 == sha)
        let newer = try good.isNewer(than: "1.9.99")
        let older = try good.isNewer(than: "1.11.0")
        let equal = try good.isNewer(than: "1.10.0")
        precondition(newer && !older && !equal)
        precondition((try? good.offer(architecture: "x86_64")) == nil)
        precondition((try? release(url).offer(architecture: "arm64")) == nil)
        precondition((try? release(url, digest: "sha256:" + sha + "0").offer(architecture: "arm64")) == nil)
        let unrelated = URL(string: "https://github.com/other/tactora/releases/download/v1.10.0/" + file)!
        precondition((try? release(unrelated, digest: "sha256:" + sha).offer(architecture: "arm64")) == nil)
        for tag in ["v1.x.4", "v1.22", "v01.0.0", "1.99.0", "v../../..", "v1.1.1-beta"] {
            precondition((try? release(url, tag: tag).isNewer(than: "1.0.0")) == nil)
        }
        print("PASS: semantic ordering, exact GitHub origin, architecture, SHA-256 and malformed tags")
        let manifest = dir.appendingPathComponent("latest.json")
        let data = try JSONSerialization.data(withJSONObject: ["version": "1.10.0", "build": 201, "sha256": sha])
        try data.write(to: manifest)
        func local(_ version: String, _ build: Int) throws -> UpdateOffer? {
            try UpdateOffer.local(newerThan: version, build: build, directory: dir)
        }
        let missing = try local("1.9.99", 200)
        precondition(missing == nil)
        let archive = dir.appendingPathComponent("Tactora-1.10.0-build201-\(UpdateOffer.architecture).zip")
        try Data().write(to: archive)
        let next = try local("1.10.0", 200)
        let noChange = try local("1.10.0", 201)
        let rollback = try local("1.11.0", 198)
        precondition(next?.build == 201 && next?.archive == archive && noChange == nil && rollback == nil)
        print("PASS: local updates work offline, ignore missing packages, installed builds and downgrades")
        if CommandLine.arguments.contains("--live") {
            let current = try await OnlineRelease.latest()
            guard let actual = try current.offer() else { throw URLError(.resourceUnavailable) }
            let downloaded = try await UpdateDownload { _, _ in }.fetch(actual.archive)
            defer { try? FileManager.default.removeItem(at: downloaded) }
            let digest = SHA256.hash(data: try Data(contentsOf: downloaded)).map { String(format: "%02x", $0) }.joined()
            precondition(digest == actual.sha256)
            print("PASS: downloaded public GitHub release \(current.version), verified digest, no installation")
        }
    }
}
