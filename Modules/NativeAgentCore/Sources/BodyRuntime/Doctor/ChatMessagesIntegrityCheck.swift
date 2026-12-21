import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `ChatMessagesIntegrityCheck.swift` | Validate saved chat rows and pass exact-revision source counts to the session identity check |

actor ChatMessagesScanCache {
    struct Entry: Sendable {
        let stamp: SnapshotTailOpLog.FileStamp
        let totalLines: Int
        let malformedLines: Int
        let unreadable: Bool
        let identity: SessionIdentityLedger.FileSummary?
    }

    private(set) var entries: [String: Entry] = [:]

    func lookup(path: String, stamp: SnapshotTailOpLog.FileStamp?) -> Entry? {
        guard let stamp, let entry = entries[path], entry.stamp == stamp else { return nil }
        return entry
    }

    func store(path: String, entry: Entry) {
        entries[path] = entry
    }

    func retain(paths: Set<String>, under prefix: String) -> [String: Entry] {
        entries = entries.filter { !$0.key.hasPrefix(prefix) || paths.contains($0.key) }
        return entries
    }
}

public struct ChatMessagesIntegrityCheck: DoctorCheck {
    public let id: String = "chat_messages"
    public let title: String = "Chat Message Logs"
    let root: URL

    static let sharedScanCache = ChatMessagesScanCache()

    public init(root: URL = defaultDataRoot()) {
        self.root = root
    }

    private func inspect(_ file: URL, history: SessionHistoryReader, matching fingerprint: SnapshotTailOpLog.FileStamp?) throws
        -> (total: Int, malformed: Int, identity: SessionIdentityLedger.FileSummary?) {
        guard let id = NativeAgentChatSessionID.normalizedPathComponent(file.deletingPathExtension().lastPathComponent)
        else { throw CocoaError(.fileReadInvalidFileName) }
        let path = try history.transcriptPath(for: id, transcriptURL: file)
        let (data, stamp) = try ContactThread.inspectionBytes(at: path)
        _ = try UTF8Span(validating: data.span)
        var total = 0, malformed = 0
        var identity: SessionIdentityLedger.FileSummary? = stamp == fingerprint ? .init(stamp: stamp) : nil
        func jsonWhitespace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 13 }
        ContactThread.visitPhysicalRows(in: data) { line, _, _ in
            guard !line.isEmpty else { identity = nil; return }
            total += 1
            let bytes: Data
            if line.first == 123, line.last == 125 {
                bytes = line
            } else {
                let trimmed = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { identity = nil; return }
                if trimmed.utf8.count != line.count,
                   line.drop(while: jsonWhitespace).first != 123 || line.reversed().drop(while: jsonWhitespace).first != 125 {
                    identity = nil
                }
                bytes = Data(trimmed.utf8)
            }
            guard let fields = try? ContactThread.decodeRow(bytes), ContactThread.Line.isSavedMessage(fields) else {
                malformed += 1
                identity = nil
                return
            }
            identity?.observe(.object(fields))
        }
        return (total, malformed, identity)
    }

    public func run() async -> CheckResult {
        await scan().result
    }

    func scan() async -> (result: CheckResult, checked: [String: ChatMessagesScanCache.Entry]) {
        let dir = DataRootPaths.chatDirectory(in: root)
            .appendingPathComponent("messages", isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return (CheckResult(source: "chat/messages/",
                id: id,
                title: title,
                status: "warn",
                detail: "Chat message directory is missing at \(dir.path).",
                harm: "New conversation messages cannot be saved.",
                repair: nil
            ), [:])
        }

        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil
            ).filter { $0.pathExtension == "jsonl" }
        } catch {
            return (CheckResult(source: "chat/messages/",
                id: id,
                title: title,
                status: "fail",
                detail: "Could not list chat message directory: \(error.localizedDescription)",
                harm: "Saved conversation messages cannot be read.",
                human_action: StorageCheck.accessStep(dir.path), ask: .permission
            ), [:])
        }

        var totalLines = 0
        var malformedLines = 0
        var malformedFiles: [URL] = []

        var scannedPaths: Set<String> = []
        let history = SessionHistoryReader(dataRoot: root)

        for file in files {
            let cacheKey = file.standardizedFileURL.path
            let fingerprint = ContactThread.regularFileRevision(at: file)
            if let memo = await Self.sharedScanCache.lookup(path: cacheKey, stamp: fingerprint) {
                scannedPaths.insert(cacheKey)
                totalLines += memo.totalLines
                malformedLines += memo.malformedLines
                if memo.unreadable || memo.malformedLines > 0 { malformedFiles.append(file) }
                continue
            }
            var fileMalformed = 0
            var fileTotal = 0
            var unreadable = false
            var identity: SessionIdentityLedger.FileSummary?
            do {
                (fileTotal, fileMalformed, identity) = try inspect(file, history: history, matching: fingerprint)
                unreadable = fileMalformed > 0
            } catch {
                unreadable = true
            }
            totalLines += fileTotal
            if let fingerprint, ContactThread.regularFileRevision(at: file) == fingerprint {
                scannedPaths.insert(cacheKey)
                await Self.sharedScanCache.store(
                    path: cacheKey,
                    entry: .init(
                        stamp: fingerprint,
                        totalLines: fileTotal, malformedLines: fileMalformed, unreadable: unreadable,
                        identity: identity
                    )
                )
            }
            malformedLines += fileMalformed
            if unreadable || fileMalformed > 0 { malformedFiles.append(file) }
        }

        let checked = await Self.sharedScanCache.retain(
            paths: scannedPaths, under: dir.standardizedFileURL.path + "/"
        )

        if malformedLines > 0 || !malformedFiles.isEmpty {
            return (CheckResult(source: malformedFiles.map { "chat/messages/" + $0.lastPathComponent }.joined(separator: ", "),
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
                        """) } : nil), checked)
        }
        return (CheckResult(source: "chat/messages/",
            id: id,
            title: title,
            status: "ok",
            detail: "Chat message logs are valid (\(files.count) file(s), \(totalLines) row(s))."
        ), checked)
    }
}
