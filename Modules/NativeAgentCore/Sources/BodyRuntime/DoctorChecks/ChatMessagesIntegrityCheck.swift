import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `ChatMessagesIntegrityCheck.swift` | Check bounded message samples and cache matching file readings |

/// Reuse counts only for matching canonical-path fingerprints; recompute each run's verdict.
actor ChatMessagesScanCache {
    struct Entry: Sendable, Equatable {
        let stamp: SnapshotTailOpLog.FileStamp
        let totalLines: Int
        let malformedLines: Int
        let unreadable: Bool
    }

    private var entries: [String: Entry] = [:]

    func lookup(path: String, stamp: SnapshotTailOpLog.FileStamp?) -> Entry? {
        guard let stamp, let entry = entries[path], entry.stamp == stamp else { return nil }
        return entry
    }

    func store(path: String, entry: Entry) {
        entries[path] = entry
    }

    func retain(paths: Set<String>, under prefix: String) {
        entries = entries.filter { !$0.key.hasPrefix(prefix) || paths.contains($0.key) }
    }
}

public struct ChatMessagesIntegrityCheck: DoctorCheck {
    public let id: String = "chat_messages"
    public let title: String = "Chat Message Logs"
    private let root: URL

    static let sharedScanCache = ChatMessagesScanCache()

    /// Resolve symlinks for shared memo identity and directory-scoped eviction.
    static func cacheKey(_ url: URL) -> String {
        url.resolvingSymlinksInPath().path
    }

    public init(root: URL = defaultDataRoot()) {
        self.root = root
    }

    public func run() async -> CheckResult {
        let dir = DataRootPaths.chatDirectory(in: root)
            .appendingPathComponent("messages", isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return CheckResult(source: "chat/messages/",
                id: id,
                title: title,
                status: "warn",
                detail: "Chat message directory is missing at \(dir.path).",
                harm: "New conversation messages cannot be saved.",
                repair: nil
            )
        }

        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil
            ).filter { $0.pathExtension == "jsonl" }
        } catch {
            return CheckResult(source: "chat/messages/",
                id: id,
                title: title,
                status: "fail",
                detail: "Could not list chat message directory: \(error.localizedDescription)",
                harm: "Saved conversation messages cannot be read.",
                human_action: StorageCheck.accessStep(dir.path), ask: .permission
            )
        }

        var totalLines = 0
        var malformedLines = 0
        var malformedFiles: [URL] = []

        var scannedPaths: Set<String> = []
        let history = SessionHistoryReader(dataRoot: root)

        for file in files {
            let cacheKey = Self.cacheKey(file)
            scannedPaths.insert(cacheKey)
            let fingerprint = SnapshotTailOpLog.fileStamp(file).flatMap { $0 == .absent ? nil : $0 }
            if let memo = await Self.sharedScanCache.lookup(path: cacheKey, stamp: fingerprint) {
                totalLines += memo.totalLines
                malformedLines += memo.malformedLines
                if memo.unreadable || memo.malformedLines > 0 { malformedFiles.append(file) }
                continue
            }
            var fileMalformed = 0
            var fileTotal = 0
            var unreadable = false
            do {
                let result = try await history.messagesWithStats(
                    forSessionId: file.deletingPathExtension().lastPathComponent,
                    strictEvidence: true, transcriptURL: file
                )
                fileTotal = result.stats.linesRead
                fileMalformed = result.stats.malformedRowCount + result.stats.invalidShapeRowCount
                // A listed file disappearing during this read is not an empty transcript.
                if result.stats.mode == "missing" { throw CocoaError(.fileReadNoSuchFile) }
                _ = try result.checkedMessages()
            } catch {
                unreadable = true
            }
            totalLines += fileTotal
            if let fingerprint {
                await Self.sharedScanCache.store(
                    path: cacheKey,
                    entry: .init(
                        stamp: fingerprint,
                        totalLines: fileTotal, malformedLines: fileMalformed, unreadable: unreadable
                    )
                )
            }
            malformedLines += fileMalformed
            if unreadable || fileMalformed > 0 { malformedFiles.append(file) }
        }

        await Self.sharedScanCache.retain(
            paths: scannedPaths, under: Self.cacheKey(dir) + "/"
        )

        if malformedLines > 0 || !malformedFiles.isEmpty {
            return CheckResult(source: malformedFiles.map { "chat/messages/" + $0.lastPathComponent }.joined(separator: ", "),
                id: id,
                title: title,
                status: "fail",
                detail: "\(malformedLines) malformed or invalid chat message row(s); \(malformedFiles.count) transcript file(s) damaged or unavailable.",
                harm: "Parts of saved conversations cannot be read.",
                repair: nil,
                human_action: malformedLines == 0 ? malformedFiles.first.map { ToolFailureError.fileRepairInstruction($0,
                    shape: """
                        This transcript holds one saved chat message JSON object per line, retaining the original message identities, roles, content \
                        and ordering.
                        """) } : nil)
        }
        return CheckResult(source: "chat/messages/",
            id: id,
            title: title,
            status: "ok",
            detail: "Chat message logs are valid (\(files.count) file(s), \(totalLines) row(s))."
        )
    }
}
