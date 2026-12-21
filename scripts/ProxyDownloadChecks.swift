import Foundation

@main
struct ProxyDownloadChecks {
    static func main() async throws {
        let base = CommandLine.arguments[1]
        func target(_ path: String) -> URL { URL(string: base + "/" + path + "?token=PRIVATE%2Btest&n=1")! }
        let result = try await ProxyFiles.fetch(target("profile"))
        precondition(result.quota?.remaining == 60 && result.quota?.expire == Date(timeIntervalSince1970: 2000000000))
        precondition(result.body == Data("proxies: []".utf8))
        for path in ["redirect", "empty", "large", "missing", "geo"] {
            do {
                _ = try await ProxyFiles.download(target(path), geo: path == "geo")
                fatalError("Unexpected success for \(path)")
            } catch {
                precondition(!error.localizedDescription.contains("PRIVATE"))
            }
        }
        for invalid in ["file:///tmp/config.yaml", "ftp://example.invalid/test", "http://", "http://user:password@example.invalid", "http://example.invalid/#test"] {
            do { _ = try ProxyFiles.subscriptionURL(invalid); fatalError("Unexpected URL accepted") }
            catch { precondition(!error.localizedDescription.contains("password")) }
        }
        print("PASS: HTTP download, size cap, no redirects, HTTPS-only geo and error redaction")
    }
}
