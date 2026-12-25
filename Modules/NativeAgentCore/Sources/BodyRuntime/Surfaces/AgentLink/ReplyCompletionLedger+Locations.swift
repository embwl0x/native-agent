import Foundation
// Blueprint: | `ReplyCompletionLedger+Locations.swift` | The doors replies are kept under for Claude, contacts and the user. |

extension ReplyCompletionLedger {
    static func claudeReplies(dataRoot: URL) -> Self { Self(door: .claudeReply, dataRoot: dataRoot) }

    static func contactReplies(dataRoot: URL) -> Self { Self(door: .contactReply, dataRoot: dataRoot) }

    static func humanReplies(dataRoot: URL, ownerInstanceId: String = ReplyCompletionLedger.processOwnerInstanceId) -> Self {
        Self(door: .humanReply, ownerInstanceId: ownerInstanceId, dataRoot: dataRoot)
    }
}
