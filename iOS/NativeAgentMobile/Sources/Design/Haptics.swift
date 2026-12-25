import NativeAgentShared
// Blueprint: | `Haptics.swift` | The phone's gate on `NativeAgentTick`: silent while the phone hears the user, and the ticks of a message sent and a reply finished |

@MainActor
enum Haptics {
    static var isRecording: @MainActor () -> Bool = { false } {
        didSet { NativeAgentTick.isHushed = isRecording }
    }

    static func send() { NativeAgentTick.light.play() }
    static func replyFinalized() { NativeAgentTick.soft.play() }
}
