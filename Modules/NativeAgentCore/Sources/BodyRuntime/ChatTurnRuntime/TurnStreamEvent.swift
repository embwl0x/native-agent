import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnStreamEvent.swift` | Carry transient stream events and terminal turn results |

public enum TurnStreamEvent: Sendable {
    case delta(String)
    /// Reversible display state; never terminal or persistence evidence.
    case replyTextSettled(Bool)
    case toolUse(name: String, input: JSONValue)
    case toolResult(name: String, output: JSONValue)
    case unstartedStep(id: String, name: String, disposition: TurnFace.Step.Disposition)
    /// Live tool status from ToolNoticeBus is visible during dispatch and never enters the durable reply.
    case notice(kind: String, text: String)
    case final(TurnEngineResult)
    case error(String)
    /// Streamed bytes that are not words yet (a thought, held text, a named call's input). Movement only, never reply or evidence.
    case writing(TurnCallWriting?)
}
