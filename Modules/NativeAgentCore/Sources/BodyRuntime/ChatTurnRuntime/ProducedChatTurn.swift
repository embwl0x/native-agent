import MindCore
import NativeAgentShared
// Blueprint: | `ProducedChatTurn.swift` | Result and delivery evidence held for settlement |

struct ProducedChatTurn: Sendable {
    let result: TurnEngineResult
    let context: TurnContext?
    let attachments: [MultimodalAttachment]
    let answerID: String
    let cognitiveProjection: (request: CognitiveCapsuleRequest, projection: CognitionAtTurn)?
}
