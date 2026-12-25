import MindCore
import NativeAgentShared
// Blueprint: | `ProducedChatTurn.swift` | Result and delivery evidence held for settlement, one reference to everything that settles it |

final class ProducedChatTurn: Sendable {
    let result: TurnEngineResult
    let context: TurnContext?
    let attachments: [MultimodalAttachment]
    let cognitiveProjection: (request: CognitiveCapsuleRequest, projection: CognitionAtTurn)?

    init(result: TurnEngineResult, context: TurnContext?, attachments: [MultimodalAttachment],
         cognitiveProjection: (request: CognitiveCapsuleRequest, projection: CognitionAtTurn)?) {
        (self.result, self.context, self.attachments) = (result, context, attachments)
        self.cognitiveProjection = cognitiveProjection
    }
}
