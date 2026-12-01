import Foundation

enum BoundedFileReader {
    struct TooLarge: LocalizedError {
        let maximumBytes: Int
        var errorDescription: String? {
            "File exceeds " + ByteCountFormatter.string(fromByteCount: Int64(maximumBytes), countStyle: .memory)
        }
    }

    static func read(_ url: URL, maximumBytes: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard try handle.seekToEnd() <= UInt64(maximumBytes) else { throw TooLarge(maximumBytes: maximumBytes) }
        try handle.seek(toOffset: 0)
        var data = Data()
        // Keep a hard bound even when a file grows after the initial size check.
        while let chunk = try handle.read(upToCount: min(256 * 1024, maximumBytes - data.count + 1)), !chunk.isEmpty {
            guard chunk.count <= maximumBytes - data.count else { throw TooLarge(maximumBytes: maximumBytes) }
            data.append(chunk)
        }
        return data
    }
}
