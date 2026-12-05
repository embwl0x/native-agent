import Foundation
import ImageIO
import UniformTypeIdentifiers
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TranscriptAttachmentPreviews.swift` | Prepare and cache attachment thumbnails |

public actor TranscriptAttachmentPreviews {
    public static let shared = TranscriptAttachmentPreviews()
    private struct Entry {
        let identity: SnapshotTailOpLog.FileStamp
        let preview: TranscriptAttachmentPreview
    }
    private var entries: [String: Entry] = [:]
    private var oldestFirst: [String] = []
    private let byteLimit = 16 * 1024 * 1024
    private let entryLimit = 128

    private func remove(_ path: String) {
        entries.removeValue(forKey: path)
        oldestFirst.removeAll { $0 == path }
    }

    public func read(_ path: String?) -> TranscriptAttachmentPreview {
        guard let path, !path.isEmpty else { return .init(png: nil) }
        let url = URL(fileURLWithPath: path)
        guard let identity = SnapshotTailOpLog.fileStamp(url), identity != .absent else {
            remove(path)
            return .init(png: nil)
        }
        if let entry = entries[path], entry.identity == identity {
            oldestFirst.removeAll { $0 == path }
            oldestFirst.append(path)
            return entry.preview
        }
        remove(path)
        let preview = TranscriptAttachmentPreview(path: path)
        // A file replaced during decoding has no certified preview; read its actual identity on the next request.
        guard SnapshotTailOpLog.fileStamp(url) == identity else { return .init(png: nil) }
        let cost = preview.png?.count ?? 0
        // An oversized result can serve this read without being retained by the shared cache.
        if cost <= byteLimit {
            while let oldest = oldestFirst.first,
                  entries.count >= entryLimit || entries.values.reduce(0, { $0 + ($1.preview.png?.count ?? 0) }) + cost > byteLimit {
                remove(oldest)
            }
            entries[path] = Entry(identity: identity, preview: preview)
            oldestFirst.append(path)
        }
        return preview
    }
}
