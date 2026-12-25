import Foundation
// Blueprint: | `VoiceFace.swift` | Voice operation, transcript with live speech segments, phase and how loud the voice is, in quarters |

public struct VoiceFace: FaceValue {
    public var operation: UUID
    public var session: String?
    public var message: String?
    public var phase: FaceVoicePhase
    public var text: String?
    public var segments: [SpeechUtterance.Hypothesis.Segment]?
    public var attachment: FaceAttachment?
    public var state: FaceReadState
    public var loudness = 0.0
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
