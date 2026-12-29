import Darwin
import Foundation
import PersistenceCore
// Blueprint: | `CloudFiles.swift` | One file in iCloud Drive: whether its bytes are on this Mac, whether they have been sent, republishing a failed upload in place, and bringing them down until they are here or iCloud says why not |

enum CloudFiles {
    static func isHere(_ url: URL) throws -> Bool {
        guard let info = try CopyFiles.entry(url) else { throw CocoaError(.fileReadNoSuchFile) }
        return info.st_flags & UInt32(SF_DATALESS) == 0
    }

    static func ask(for url: URL) {
        guard (try? isHere(url)) == false else { return }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
    }

    static func bringDown(_ url: URL) async throws {
        guard try !isHere(url) else { return }
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
        while try !isHere(url) {
            try await Task.sleep(for: .seconds(1))
            let fresh = URL(fileURLWithPath: url.path)
            if let failure = try fresh.resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey]).ubiquitousItemDownloadingError {
                if DiskRoom.full(failure) { throw failure }
                throw CopyFiles.error(503, "iCloud could not bring \(url.lastPathComponent) down: \(failure.localizedDescription)")
            }
        }
    }

    static func republish(_ file: URL) throws {
        try CopyFiles.requireFile(file)
        guard case .failed = try sending(file), try isHere(file) else { return }
        let stamp = SnapshotTailOpLog.fileStamp(file)
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: stage) }
        try FileManager.default.copyItem(at: file, to: stage)
        let handle = try FileHandle(forWritingTo: stage)
        try handle.synchronize()
        try handle.close()
        try Task.checkCancellation()
        guard stamp != nil, stamp == SnapshotTailOpLog.fileStamp(file) else { throw CocoaError(.fileReadUnknown) }
        guard unsafe rename(stage.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try DurableFiles.syncDirectory(file.deletingLastPathComponent())
    }

    enum Sending: Equatable { case sent, waiting, failed(String) }

    static func sending(_ url: URL) throws -> Sending {
        let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey])
        if let failure = values.ubiquitousItemUploadingError { return .failed(failure.localizedDescription) }
        return values.ubiquitousItemIsUploaded == true ? .sent : .waiting
    }
}
