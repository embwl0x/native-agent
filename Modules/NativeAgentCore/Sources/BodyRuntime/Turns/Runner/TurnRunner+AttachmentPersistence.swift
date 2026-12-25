import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import UniformTypeIdentifiers
// Blueprint: | `TurnRunner+AttachmentPersistence.swift` | Persist attachment bytes under their own kind of file |

extension TurnRunner {
    nonisolated static func attachmentURL(_ attachment: MultimodalAttachment, chatRoot: URL, runId: String, index: Int) -> URL {
        let given = (attachment.name.map { ($0 as NSString).pathExtension }.trimmedNonEmpty
            ?? UTType(mimeType: attachment.mime)?.preferredFilenameExtension ?? "").lowercased()
        let ending = given.count <= 16 && given.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) } ? given : ""
        return chatRoot.appendingPathComponent("attachments/\(runId)/\(index)" + (ending.isEmpty ? "" : "." + ending))
    }

    nonisolated static func persistAttachment(_ bytes: Data, of attachment: MultimodalAttachment, chatRoot: URL, runId: String, index: Int) async throws -> URL {
        let path = attachmentURL(attachment, chatRoot: chatRoot, runId: runId, index: index)
        try await DurableFiles.writeDataAtomicDurableAsync(bytes, to: path)
        return path
    }
}
