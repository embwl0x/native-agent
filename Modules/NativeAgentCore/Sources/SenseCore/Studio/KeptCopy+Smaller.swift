@unsafe @preconcurrency import AVFoundation
import Foundation
import ImageIO
import NativeAgentShared
import UniformTypeIdentifiers
// Blueprint: | `KeptCopy+Smaller.swift` | The smaller copy a door that carries only so much sends in place of a film, a sound or a picture: made once beside the kept copy, the largest that fits, and used again; the kept copy stands untouched, and what has no smaller form has none |

extension KeptCopy {
    package static func smaller(of file: URL, within limit: Int, matching rendition: InHand.Rendition) -> URL? {
        if let copy = try? ready(file, within: limit), copy != file, rendition.matches(copy) { return copy }
        guard let folder = smallerFolder(file, limit),
              let saved = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return nil }
        return saved.first { !$0.lastPathComponent.hasPrefix(".") && rendition.matches($0)
            && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    package static func ready(_ file: URL, within limit: Int) throws -> URL? {
        guard try size(of: file) > limit else { return file }
        return try cached(in: destination(file, limit), within: limit)
    }

    private static func destination(_ file: URL, _ limit: Int) throws -> URL {
        let source = try checked(file, mapped: true).digest
        guard let folder = smallerFolder(file, limit) else { throw CocoaError(.fileReadUnknown) }
        return folder.appendingPathComponent(source, isDirectory: true)
    }

    private static func cached(in folder: URL, within limit: Int) throws -> URL? {
        let files = FileManager.default
        let marks: [URL]
        do { marks = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        guard let mark = marks.first(where: { !$0.lastPathComponent.hasPrefix(".") }) else { return nil }
        guard let copy = try files.contentsOfDirectory(at: mark, includingPropertiesForKeys: nil).first(where: { !$0.lastPathComponent.hasPrefix(".") }),
              mark.lastPathComponent.count == 32, try size(of: copy) <= limit,
              try checked(copy, mapped: true).digest.hasPrefix(mark.lastPathComponent) else { throw Changed() }
        return copy
    }

    @concurrent package static func fitting(_ file: URL, within limit: Int) async throws -> URL? {
        guard try size(of: file) > limit else {
            _ = try checked(file, mapped: true)
            return file
        }
        let folder = try destination(file, limit)
        return try await SmallerCopies.shared.made(folder.path) {
            if let copy = try cached(in: folder, within: limit) { return copy }
            let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: snapshot) }
            try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: false)
            let source = snapshot.appendingPathComponent(file.lastPathComponent)
            try FileManager.default.copyItem(at: file.resolvingSymlinksInPath(), to: source)
            guard try checked(source, mapped: true).digest == folder.lastPathComponent else { throw Changed() }
            return try await make(source, within: limit, in: folder)
        }
    }

    private static func size(of file: URL) throws -> Int {
        do {
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw CocoaError(.fileReadUnknown) }
            return size
        } catch CocoaError.fileReadNoSuchFile { throw Changed() }
    }

    private static func smallerFolder(_ file: URL, _ limit: Int) -> URL? {
        guard let facts = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), let size = facts.fileSize,
              let changed = facts.contentModificationDate else { return nil }
        return file.deletingLastPathComponent().appendingPathComponent("smaller-\(limit)-\(size)-\(Int64(changed.timeIntervalSince1970 * 1_000))-" + mark(Data(file.lastPathComponent.utf8)), isDirectory: true)
    }

    private static func make(_ file: URL, within limit: Int, in folder: URL) async throws -> URL? {
        let named = file.deletingPathExtension().lastPathComponent
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func keep(_ coming: URL, as type: String) throws -> URL? {
            guard try (1...limit).contains(size(of: coming)) else { return nil }
            let staging = folder.appendingPathComponent("." + UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            let made = try KeptCopy.write(Data(contentsOf: coming), named: named + "." + type, in: staging)
            let target = folder.appendingPathComponent(made.deletingLastPathComponent().lastPathComponent, isDirectory: true)
            try FileManager.default.moveItem(at: made.deletingLastPathComponent(), to: target)
            return target.appendingPathComponent(made.lastPathComponent)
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
    private var making: [String: Task<URL?, Error>] = [:]

    func made(_ key: String, _ make: @escaping @Sendable () async throws -> URL?) async throws -> URL? {
        if let now = making[key] { return try await now.value }
        let work = Task.detached(priority: .utility) { try await make() }
        making[key] = work
        defer { making[key] = nil }
        return try await work.value
    }
}
