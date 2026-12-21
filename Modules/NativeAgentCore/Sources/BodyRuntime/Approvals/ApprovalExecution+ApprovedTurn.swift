import NativeAgentCore
import MacNerves
import MindCore
// Blueprint: | `ApprovalExecution+ApprovedTurn.swift` | Approved effect turn constructed from its host context and resolution envelope. |

public extension ApprovalExecution {
    internal func approvedEffectTurn(from record: ApprovalRecord) async -> Turn {
        let host = await ApprovalLifecycleBus.shared.hostContext(record)
        let envelope = TurnEnvelope.personOnMac("approval:" + record.id)
        return (host?.turn ?? Turn(dataRoot: dataRoot, id: record.cause ?? record.id, run: record.id)).with(\.envelope, envelope)
    }
}
