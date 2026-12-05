import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `SwiftNativeChatOrchestrationClient+AttachmentPersistence.swift` | Persist attachment bytes and apply exact speech corrections |

extension SwiftNativeChatOrchestrationClient {
    nonisolated static func attachmentURL(chatRoot: URL, runId: String, index: Int) -> URL {
        chatRoot.appendingPathComponent("attachments/\(runId)/\(index)")
    }

    nonisolated static func persistAttachment(_ bytes: Data, chatRoot: URL, runId: String, index: Int) async throws -> URL {
        let path = attachmentURL(chatRoot: chatRoot, runId: runId, index: index)
        try await SwiftNativePersistenceCore.writeDataAtomicDurableAsync(bytes, to: path)
        return path
    }

    /// Only an exact transport reference from the original speaker can replace
    /// a transcript face. The audio and every recognition hypothesis stay put.
    public func correctSpeechTranscript(sessionId: String, reference: String, text: String) async throws -> Bool {
        let sessionId = try Self.resolveSessionId(sessionId)
        let path = dataRoot.appendingPathComponent("chat/messages/\(sessionId).jsonl")
        guard FileManager.default.fileExists(atPath: path.path) else { return false }
        ChatSessionIndexFile.beginTranscriptIndexSync(at: path)
        defer { ChatSessionIndexFile.endTranscriptIndexSync(at: path) }
        let changed = try await SwiftNativePersistenceCore.withFileLock(path) {
            var (rows, report) = try await SwiftNativePersistenceCore.readJSONLReporting(path)
            guard report.isClean else { throw ChatOrchestrationError.underlying("Repair the unreadable conversation before correcting its transcript.") }
            var changed = false
            for index in rows.indices {
                guard case .object(var row) = rows[index], row["role"] == .string("user"),
                      case .object(var metadata)? = row["metadata"],
                      case .array(var attachments)? = metadata["attachments"] else { continue }
                for item in attachments.indices {
                    guard case .object(var attachment) = attachments[item], let evidence = attachment["utterance"] else { continue }
                    var utterance = try JSONDecoder().decode(SpeechUtterance.self, from: evidence.serializedData(pretty: false))
                    guard utterance.correctionReferences?.contains(reference) == true else { continue }
                    let oldFace = utterance.face
                    utterance.correctedText = text
                    attachment["utterance"] = try JSONValue.parse(JSONEncoder().encode(utterance))
                    attachments[item] = .object(attachment)
                    if case .string(let content)? = row["content"], content.hasSuffix(oldFace) {
                        row["content"] = .string(String(content.dropLast(oldFace.count)) + utterance.face)
                    }
                    changed = true
                }
                metadata["attachments"] = .array(attachments)
                row["metadata"] = .object(metadata)
                rows[index] = .object(row)
            }
            if changed { try ContactThread.replace(rows, to: path) }
            return changed
        }
        if changed {
            await bumpSessionTranscriptGeneration(sessionId: sessionId)
            NotificationCenter.default.post(ChatTranscriptDidChange(sessionID: sessionId), subject: sessionId as NSString)
        }
        return changed
    }
}
