import Foundation
import UIKit
import NativeAgentShared
// Blueprint: | `ChatPresentation.swift` | Phone attachment previews |

extension ChatAttachmentSummary {
    func picture(decoded: Bool) -> UIImage? {
        guard TranscriptAttachmentKind(type: type) == .image || shape != nil,
              let base64, let data = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return decoded ? MobileChatAttachmentPreparation.thumbnail(from: data, maxDimension: 780) : UIImage(data: data)
    }

    @concurrent nonisolated func decodedPicture() async -> UIImage? { picture(decoded: true) }
}
