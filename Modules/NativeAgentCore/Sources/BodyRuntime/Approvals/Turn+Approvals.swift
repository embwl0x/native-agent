import Foundation
import NativeAgentCore
import MacNerves
import MindCore
import PersistenceCore
// Blueprint: | `Turn+Approvals.swift` | `ApprovalResolutionProvenance.resolvingTurn`: tap envelopes; message records recreate no user authority; a card whose record of who steered it does not read is steered by an agent nobody named |

extension ApprovalResolutionProvenance {
    public func resolvingTurn(dataRoot: URL) -> Turn {
        let envelope: TurnEnvelope = switch self {
        case .local: .personOnMac("mac_ui:approval")
        case .telegram(let chat, let user): TurnEnvelope(surface: "telegram", verifiedChatId: chat, verifiedUserId: user)
        case .signedIOS: TurnEnvelope(surface: "ios")
        case .userMessage: .native("approval:person_message")
        }
        return Turn(dataRoot: dataRoot).with(\.envelope, envelope)
    }
}

extension PeerDataTaint {
    static func steerOrUnrecorded(in record: JSONValue?) -> (sources: [String], elevated: [String]) {
        do { return try steer(in: record) }
        catch {
            nativeLog("%@", error.localizedDescription)
            return ([unrecorded], [])
        }
    }
}
