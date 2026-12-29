import Foundation
import NativeAgentShared
// Blueprint: | `VoiceTake.swift` | One opening of the microphone: its conversation and pairing, sound and recognition, what was on screen as each utterance began, what was heard and how it ended |

@MainActor
final class VoiceTake {
    enum Ending: Equatable { case sent, kept(String), discarded }
    struct Onset { let viewpoint: MessageViewpoint? }

    let first = UUID()
    var hasSpoken = false
    var closingID: UUID?
    let pairing: String
    let sound = VoiceSound()
    let began = ContinuousClock.now
    let prepared = AsyncStream.makeStream(of: Void.self)
    var session: String?
    var passage = SpeechPassage()
    var onset: Onset?
    var endpoint = 0.0
    var isHearing = false
    var wasHeld = false
    var hasFailed = false
    var requiredActivity: VoiceActivity?
    var needsForeground = false
    var refusal: String?
    var listener: SpeechListener?
    var microphone: Task<Bool, Never>?
    var placing: Task<Void, Never>?
    var opening: Task<Void, Never>?
    var draining: Task<Void, Never>?
    var hearing: Task<Void, Never>?
    var settling: Task<Void, Never>?
    var ending: Ending?
    var saidAt: ContinuousClock.Instant?
    var microphoneReady: Duration?

    init(session: String?, pairing: String) {
        self.session = session
        self.pairing = pairing
    }

    func stopPreparing() {
        opening?.cancel()
        prepared.continuation.finish()
    }
}
