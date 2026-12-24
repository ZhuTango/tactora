import AppKit
import AVFoundation
import CryptoKit
import UniformTypeIdentifiers

enum DesktopStill {
    // Keep the file outside Caches so macOS can still read it before login items start.
    static func prepare(source: URL, folder: URL) async throws -> URL {
        let values = try FileManager.default.attributesOfItem(atPath: source.path)
        let key = "\(source.path)|\((values[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(values[.size] as? Int ?? 0)"
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = folder.appendingPathComponent(name + ".jpg")
        if (try? await WallpaperEngine.validatePhoto(file)) != nil { return file }
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 3840, height: 3840)
        // Skip opening fades, even for clips that begin with a solid black frame.
        let time = duration.isNumeric ? CMTimeMultiplyByFloat64(duration, multiplier: 0.2) : .zero
        let image = try await generator.image(at: time).image
        try Task.checkCancellation()
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw WallpaperError.invalidPhoto }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw WallpaperError.invalidPhoto }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try (data as Data).write(to: file, options: .atomic)
        return file
    }
}
