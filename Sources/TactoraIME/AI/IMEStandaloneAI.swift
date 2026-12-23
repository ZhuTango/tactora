import Foundation
import Security

enum IMEStandaloneAI {
    private static func leafCertificate(of code: SecStaticCode) -> SecCertificate? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as NSDictionary?)?[kSecCodeInfoCertificates] as? [SecCertificate] else { return nil }
        return certificates.first
    }

    private static func verifiedExecutable() throws -> URL {
        #if IME_TESTS
        if let path = ProcessInfo.processInfo.environment["TACTORA_IME_TEST_LLAMA"] {
            return URL(fileURLWithPath: path)
        }
        #endif
        var current: SecCode?
        var host, tool: SecStaticCode?
        guard let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("llama-completion"),
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              SecCodeCopySelf([], &current) == errSecSuccess, let current,
              SecCodeCopyStaticCode(current, [], &host) == errSecSuccess, let host,
              let expected = leafCertificate(of: host),
              SecStaticCodeCreateWithPath(url as CFURL, [], &tool) == errSecSuccess, let tool,
              SecStaticCodeCheckValidity(tool, [], nil) == errSecSuccess,
              let signer = leafCertificate(of: tool), CFEqual(signer, expected) else { throw IMEAIError.runtime }
        return url
    }

    static func result(from data: Data) throws -> String {
        // llama-completion only prints this marker on EOS, not when it hits the token limit.
        let marker = "[end of text]"
        guard let string = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              string.hasSuffix(marker) else { throw IMEAIError.result }
        return try IMELocalAI.checkedResult(String(string.dropLast(marker.count)))
    }

    static func rewrite(_ text: String, action: IMEAIAction) async throws -> String {
        try Task.checkCancellation()
        guard text.utf8.count <= 512, !text.contains("<|") else { throw IMEAIError.input }
        let process = Process()
        process.executableURL = try verifiedExecutable()
        process.environment = ["LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin"]
        process.arguments = ["--offline", "-m", IMEAIModel.destination.path, "-f", "/dev/stdin",
                             "-no-cnv", "--no-display-prompt", "--no-escape", "--simple-io",
                             "--temp", "0", "--color", "off", "--no-warmup", "-t", "2", "-c", "1024", "-n", "256"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input.fileHandleForReading
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let prompt = """
        <|im_start|>system
        \(action.instructions(for: text))<|im_end|>
        <|im_start|>user
        \(text)<|im_end|>
        <|im_start|>assistant

        """
        do {
            // This bounded prompt fits into an empty pipe. Finish writing before starting the
            // child so cancellation cannot cause a broken pipe while typing.
            try input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
            try input.fileHandleForWriting.close()
            try Task.checkCancellation()
            try process.run()
            return try await withTaskCancellationHandler {
                defer { if process.isRunning { process.terminate() } }
                try Task.checkCancellation()
                var data = Data()
                for try await byte in output.fileHandleForReading.bytes {
                    guard data.count < 4096 else { throw IMEAIError.result }
                    data.append(byte)
                }
                while process.isRunning { try await Task.sleep(nanoseconds: 5_000_000) }
                try Task.checkCancellation()
                guard process.terminationStatus == 0 else { throw IMEAIError.runtime }
                return try result(from: data)
            } onCancel: {
                if process.isRunning { process.terminate() }
            }
        } catch {
            try Task.checkCancellation()
            throw error as? IMEAIError ?? .runtime
        }
    }
}
