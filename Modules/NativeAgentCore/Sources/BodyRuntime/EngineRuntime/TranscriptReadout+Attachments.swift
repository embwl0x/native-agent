import Foundation
import NativeAgentShared
// Blueprint: | `TranscriptReadout+Attachments.swift` | Attach prepared previews to transcript groups and cards |

extension TranscriptReadout {
    /// Refresh attachments separately: their bytes may change without changing the transcript row or path.
    func attachmentPreviews() async -> Self {
        await Task.detached(priority: .userInitiated) {
            var rows: [ChatMessage] = []
            for original in self.messages {
                var message = original
                if var attachments = message.metadata?.attachments {
                    for index in attachments.indices where attachments[index].type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "image" {
                        attachments[index].preview = await TranscriptAttachmentPreviews.shared.read(attachments[index].path)
                    }
                    message.metadata?.attachments = attachments
                }
                rows.append(message)
            }
            var projection = self
            projection.messages = rows
            return projection
        }.value
    }
}
