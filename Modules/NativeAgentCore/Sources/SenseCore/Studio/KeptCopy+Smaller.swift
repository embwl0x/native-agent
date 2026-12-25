@unsafe @preconcurrency import AVFoundation
import Foundation
import ImageIO
import NativeAgentShared
import UniformTypeIdentifiers
// Blueprint: | `KeptCopy+Smaller.swift` | The smaller copy a door that carries only so much sends in place of a film, a sound or a picture: made once beside the kept copy, the largest that fits, and used again; the kept copy stands untouched, and what has no smaller form has none |

extension KeptCopy {
    package static func fits(_ file: URL, within limit: Int) -> Bool { size(of: file) <= limit }

    package static func smaller(of file: URL, within limit: Int) -> URL? {
        guard let folder = smallerFolder(file, limit), let held = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
        return held.first { !$0.lastPathComponent.hasPrefix(".") }
    }

    @concurrent package static func fitting(_ file: URL, within limit: Int) async -> URL? {
        if fits(file, within: limit) { return file }
        if let smaller = smaller(of: file, within: limit) { return smaller }
        guard let folder = smallerFolder(file, limit) else { return nil }
        return await SmallerCopies.shared.made(folder.path) {
            do { return try await make(file, within: limit, in: folder) }
            catch {
                nativeLog("[make] no smaller copy of a file could be made: %@", error.localizedDescription)
                return nil
            }
        }
    }

    private static func size(of file: URL) -> Int { (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

    private static func smallerFolder(_ file: URL, _ limit: Int) -> URL? {
        guard let facts = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), let size = facts.fileSize,
              let changed = facts.contentModificationDate else { return nil }
        return file.deletingLastPathComponent().appendingPathComponent("smaller-\(limit)-\(size)-\(Int64(changed.timeIntervalSince1970 * 1_000))-" + mark(Data(file.lastPathComponent.utf8)), isDirectory: true)
    }

    private static func make(_ file: URL, within limit: Int, in folder: URL) async throws -> URL? {
        let named = file.deletingPathExtension().lastPathComponent
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func keep(_ coming: URL, as type: String) throws -> URL? {
            guard size(of: coming) > 0, fits(coming, within: limit) else { return nil }
            let made = folder.appendingPathComponent(named + "." + type)
            try FileManager.default.moveItem(at: coming, to: made)
            return made
        }
        let coming = folder.appendingPathComponent("." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: coming) }
        switch ThingShape.Kind(type: file.pathExtension) {
        case .movie:
            for preset in [AVAssetExportPreset1920x1080, AVAssetExportPreset1280x720, AVAssetExportPreset960x540, AVAssetExportPreset640x480, AVAssetExportPresetLowQuality] {
                if try await export(file, preset, .mp4, to: coming, within: limit), let made = try keep(coming, as: "mp4") { return made }
            }
        case .sound:
            if try await export(file, AVAssetExportPresetAppleM4A, .m4a, to: coming, within: limit) { return try keep(coming, as: "m4a") }
        case .picture:
            for side in [6_144, 4_096, 2_560, 1_600] where try write(file, side: side, to: coming) {
                if let made = try keep(coming, as: "jpg") { return made }
            }
        case .document, .page, .model, nil: break
        }
        return nil
    }

    private static func export(_ file: URL, _ preset: String, _ type: AVFileType, to coming: URL, within limit: Int) async throws -> Bool {
        try? FileManager.default.removeItem(at: coming)
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: file), presetName: preset), session.supportedFileTypes.contains(type) else { return false }
        session.shouldOptimizeForNetworkUse = true
        guard try await session.estimatedOutputFileLengthInBytes <= Int64(limit) else { return false }
        try await session.export(to: coming, as: type)
        return true
    }

    private static func write(_ file: URL, side: Int, to coming: URL) throws -> Bool {
        try? FileManager.default.removeItem(at: coming)
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let written = CGImageDestinationCreateWithURL(coming as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(written, picture, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(written)
    }
}

private actor SmallerCopies {
    static let shared = SmallerCopies()
    private var making: [String: Task<URL?, Never>] = [:]

    func made(_ key: String, _ make: @escaping @Sendable () async -> URL?) async -> URL? {
        if let now = making[key] { return await now.value }
        let work = Task.detached(priority: .utility) { await make() }
        making[key] = work
        let made = await work.value
        making[key] = nil
        return made
    }
}
