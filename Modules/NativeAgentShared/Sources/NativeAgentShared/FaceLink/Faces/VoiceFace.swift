import Foundation
// Blueprint: | `VoiceFace.swift` | Voice operation, transcript and phase |

public struct VoiceFace: FaceValue {
    public var operation: UUID
    public var session: String?
    public var message: String?
    public var phase: FaceVoicePhase
    public var text: String?
    public var attachment: FaceAttachment?
    public var state: FaceReadState
    public init(operation: UUID, session: String?, message: String?, phase: FaceVoicePhase, text: String?,
                attachment: FaceAttachment?, state: FaceReadState) {
        self.operation = operation
        self.session = session
        self.message = message
        self.phase = phase
        self.text = text
        self.attachment = attachment
        self.state = state
    }
}
