import NativeAgentCore
import MacNerves
import MindCore
// Blueprint: | `ApprovalExecution+ApprovedTurn.swift` | Approved effect turn constructed from its host context and resolution envelope. |

public extension ApprovalExecution {
    /// These bounded domain cards carry no request envelope. Their approved
    /// effect is a local approval act; the resolving door only records who decided.
    internal func approvedEffectTurn(from record: ApprovalRecord) async -> Turn {
        let host = await ApprovalLifecycleBus.shared.hostContext(record)
        let envelope = TurnEnvelope.personOnMac("approval:" + record.id)
        return (host?.turn ?? Turn(dataRoot: dataRoot, run: record.id)).with(\.envelope, envelope)
    }
}
