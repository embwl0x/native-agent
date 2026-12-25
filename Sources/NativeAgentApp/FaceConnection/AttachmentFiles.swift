import CoreGraphics
import Foundation
import ImageIO
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `AttachmentFiles.swift` | A saved attachment's file grant and, for a picture, its upright size in pixels, read once per version of the file, the grant named by the file's own identity so every body names it alike; a file no longer on disk says so by its own code |

enum AttachmentFiles {
    struct File: Sendable {
        let grant: ResourceGrant
        let pixels: CGSize?
    }

    private static let known = Mutex<[String: (stamp: SnapshotTailOpLog.FileStamp, file: File)]>([:])

    static func read(_ attachment: PersistedAttachment, picture: Bool) throws -> File {
        guard let path = attachment.path, !path.isEmpty else {
            throw BodyFaceServices.failure("attachment_path_missing", "The saved attachment has no file path.")
        }
        let url = URL(fileURLWithPath: path)
        let name = attachment.name ?? url.lastPathComponent
        let key = (picture ? "image:" : "file:") + path + "\u{0}" + name
        let version = SnapshotTailOpLog.fileStamp(url)
        if version == .absent {
            throw BodyFaceServices.failure(FaceResolvedAttachment.gone, "The saved attachment is no longer on this Mac.")
        }
        if let held = known.withLock({ $0[key] }), held.stamp == version { return held.file }
        let bookmark = try url.bookmarkData()
        func grant(_ identity: String) -> ResourceGrant {
            .init(id: StableHash.sha256UUID(utf8: "nativeagent.attachment:" + identity), name: name, bookmark: bookmark, writable: false)
        }
        guard let stamp = version, case let .present(_, inode, size, seconds, nanos, changed, changeNanos) = stamp else {
            return File(grant: grant(path), pixels: nil)
        }
        let file = File(grant: grant("\(inode):\(size):\(seconds):\(nanos):\(changed):\(changeNanos)"), pixels: picture ? pixels(url) : nil)
        known.withLock { $0[key] = (stamp, file) }
        return file
    }

    private static func pixels(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let turned = (facts[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        return turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }
}
