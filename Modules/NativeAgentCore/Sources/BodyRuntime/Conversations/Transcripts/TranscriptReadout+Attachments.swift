import Foundation
import NativeAgentShared
// Blueprint: | `TranscriptReadout+Attachments.swift` | Attach prepared previews to the phone's transcript groups and cards |

extension TranscriptReadout {
    func attachmentPreviews() async -> Self {
        await Task.detached(priority: .userInitiated) {
            var rows: [ChatMessage] = []
            for original in self.messages {
                var message = original
                if var attachments = message.metadata?.attachments {
                    for index in attachments.indices where TranscriptAttachmentKind(type: attachments[index].type) == .image || attachments[index].shape != nil {
                        attachments[index].preview = await TranscriptAttachmentPreviews.shared.read(attachments[index].path)
                    }
                    message.metadata?.attachments = attachments
                }
                message.metadata?.shown = nil
                rows.append(message)
            }
            var projection = self
            projection.messages = rows
            return projection
        }.value
    }
}
