import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `ChatMessagesIntegrityCheck.swift` | Say which saved conversations hold rows that do not read, from the one reading the history index keeps of every transcript |

public struct ChatMessagesIntegrityCheck: DoctorCheck {
    public let id: String = "chat_messages"
    public let title: String = "Chat Message Logs"
    let root: URL

    public init(root: URL = defaultDataRoot()) {
        self.root = root
    }

    static func transcripts(in root: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: DataRootPaths.chatDirectory(in: root).appendingPathComponent("messages", isDirectory: true),
                                                    includingPropertiesForKeys: nil).filter { $0.pathExtension == "jsonl" }
    }

    public func run() async -> CheckResult {
        let dir = DataRootPaths.chatDirectory(in: root)
            .appendingPathComponent("messages", isDirectory: true)
        var isDir: ObjCBool = false
        guard unsafe FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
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
            files = try Self.transcripts(in: root)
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

        let sound = files.filter {
            ContactThread.regularFileRevision(at: $0) != nil
                && NativeAgentChatSessionID.normalizedPathComponent($0.deletingPathExtension().lastPathComponent) != nil
        }
        let held: [URL: ChatHistoryIndex.Integrity]
        do { held = try await ChatHistoryIndex.shared(dataRoot: root).integrity(of: sound) }
        catch {
            return .unread(source: "chat/index/history.sqlite", id: id, title: title,
                           detail: "The history index that reads the transcripts is unavailable: \(error.localizedDescription)")
        }
        let totalLines = held.values.reduce(0) { $0 + $1.rows }, malformedLines = held.values.reduce(0) { $0 + $1.malformed }
        let malformedFiles = files.filter { held[$0].map { $0.malformed > 0 } ?? true }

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
