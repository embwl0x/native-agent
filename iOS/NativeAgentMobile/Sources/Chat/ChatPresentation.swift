import Foundation
import UIKit
import NativeAgentShared
// Blueprint: | `ChatPresentation.swift` | Phone attachment previews |

extension ChatAttachmentSummary {
    func picture(decoded: Bool) -> UIImage? {
        guard TranscriptAttachmentKind(type: type) == .image || shape != nil,
              let base64 else { return nil }
        if base64.isEmpty {
            let file = MultimodalAttachment(id: id, type: type, base64: "", mime: mime ?? "", byteSize: byteSize ?? 0)
            guard let bytes = try? OutgoingAttachments.data(file) else { return nil }
            return MobileChatAttachmentPreparation.thumbnail(from: bytes, maxDimension: 780)
        }
        guard let data = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return decoded ? MobileChatAttachmentPreparation.thumbnail(from: data, maxDimension: 780) : UIImage(data: data)
    }

    @concurrent nonisolated func decodedPicture() async -> UIImage? { picture(decoded: true) }
}
