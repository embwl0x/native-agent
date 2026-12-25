import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnStreamEvent.swift` | Carry transient stream events and terminal turn results |

public enum TurnStreamEvent: Sendable {
    case delta(String)
    case proseKept(String)
    case replyTextSettled(Bool)
    case shown([MultimodalAttachment])
    case toolUse(id: String, name: String, input: JSONValue)
    case toolResult(id: String, name: String, output: JSONValue)
    case unstartedStep(id: String, name: String, disposition: TurnFace.Step.Disposition)
    case notice(kind: String, text: String)
    case final(TurnEngineResult)
    case error(String)
    case writing(TurnCallWriting?)
    case thinking
}
