import AVFoundation
import Foundation
import NativeAgentShared
import Observation
import UIKit
// Blueprint: | `VoiceLine.swift` | The phone's one voice line: every press comes through here, a hold says one thing and letting go sends it, a tap keeps the line open, a press while it listens ends it, sliding away cancels, and whatever interrupts it keeps what was said as the unsent message |

@MainActor @Observable
final class VoiceLine {
    static let shared = VoiceLine()
    static let shortestSpeech: Duration = .milliseconds(350)

    enum Phase: Equatable { case closed, held, open, answering }

    struct Notice: Equatable {
        enum Place: Equatable { case settings, pairing }

        let words: String
        var opens: Place?
    }

    var phase: Phase = .closed
    var liveSince: Date?
    var isSlidAway = false
    var words = ""
    var level: Float = 0
    var preparation: String?
    var notice: Notice?
    var showsPairing = false
    var ready = false
    @ObservationIgnored var interruptedPlace: ReadingPlace?
    let speaker = VoiceLineSpeaker()
    var question: Question?
    let output = VoiceOutputController()
    let playback = TalkPlayback()

    @ObservationIgnored let audio = VoiceLineAudio.shared
    @ObservationIgnored var client: PairedMacClient?
    @ObservationIgnored var take: VoiceTake?
    var finishing: [VoiceTake] = []
    @ObservationIgnored var carrying: Task<Void, Never>?
    var carried = 0
    @ObservationIgnored var conversation: String?
    @ObservationIgnored var saying: Task<Void, Never>?
    @ObservationIgnored var returnsTo: (place: String, pairing: String, outside: Bool)?
    @ObservationIgnored var pauses: [NotificationCenter.ObservationToken] = []
    @ObservationIgnored var following: [Task<Void, Never>] = []
    @ObservationIgnored var activity: VoiceActivity?
    @ObservationIgnored var lastTake: UUID?
    @ObservationIgnored var heardAt: ContinuousClock.Instant?
    @ObservationIgnored var silencedIn: Duration?
    @ObservationIgnored var background = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored var backgroundIsSpent = false
    @ObservationIgnored var isInterrupted = false
    @ObservationIgnored var cannotSpeak = false
    @ObservationIgnored var toldVoice: String?
    @ObservationIgnored private var touch: (at: ContinuousClock.Instant, take: VoiceTake?)?

    var agentName: String { iCloudSyncEngine.shared.agentDisplayName }

    private init() {
        Haptics.isRecording = { [weak self] in self?.phase != .closed }
        playback.use(speaker)
        speaker.onFailure = { [weak self] error in self?.lostVoice(error) }
        playback.onPlayable = { [weak self] run in
            guard let question = self?.question, question.reader == run else { return }
            if !question.ended { self?.question?.progress = .growing }
            TalkTimings.shared.mark(question.id, \.playable)
        }
        playback.onFirstSound = { [weak self] run in
            guard let question = self?.question, question.reader == run else { return }
            self?.question?.sounded = true
            TalkTimings.shared.mark(question.id, \.sound)
        }
        playback.onVoiceLost = { [weak self] error in
            guard let self else { return }
            if output.isSpeaking { output.lostVoice(error) } else { lostVoice(error) }
        }
        playback.onDone = { [weak self] in
            guard let self else { return }
            if output.isSpeaking { output.stop() } else { settleAnswers() }
        }
        playback.onCut = { [weak self] cut, position in
            guard let place = self?.output.place ?? self?.question?.place else { return }
            ChatStore.shared.stoppedReading(cut, at: position, in: place)
        }
        playback.onFinished = { [weak self] answer in
            guard let place = self?.output.place ?? self?.question?.place else { return }
            ChatStore.shared.finishedReading(answer, in: place)
        }
        playback.onSilenced = { [weak self] in
            guard let self, let heardAt = self.heardAt else { return }
            self.silencedIn = heardAt.duration(to: .now)
            self.heardAt = nil
        }
        watchInterruptions()
    }

    func press(from box: ChatBox) {
        guard touch == nil else { return }
        isSlidAway = false
        touch = (at: .now, take: take ?? listen(as: .held, from: box))
    }

    func release(away: Bool) {
        guard let (pressedAt, pressed) = touch else { return }
        touch = nil
        isSlidAway = false
        guard let pressed, pressed === take else { return }
        switch phase {
        case .open: if !away { finish() }
        case .held:
            if away { return cancel() }
            let isTooShort = pressedAt.duration(to: .now) < Self.shortestSpeech
            if isTooShort || pressed.asksPermission { keepOpen() } else { finish() }
        case .closed, .answering: break
        }
    }

    func touchWasTaken() {
        Task {
            let pressed = touch?.take
            touch = nil
            isSlidAway = false
            guard let pressed, pressed === take, phase == .held else { return }
            if pressed.asksPermission { keepOpen() } else { leave("The press was interrupted before these words were sent.") }
        }
    }

    func tap(from box: ChatBox? = nil) {
        if take != nil { finish() } else { listen(as: .open, from: box) }
    }

    func pressFromOutside(_ step: VoicePress.Step) async -> VoicePress.Answer {
        let inFront: Bool
        switch step {
        case .press:
            if take != nil {
                finish()
                return .heard
            }
            inFront = UIApplication.shared.applicationState == .active
        case .foreground(let previous):
            guard take == nil, lastTake == previous else { return .refused("Another press took the microphone.") }
            inFront = true
        }
        guard inFront || VoicePermission.isGiven && ChatStore.shared.currentPairing != nil else {
            return .needsApp(after: lastTake)
        }
        guard let take = listen(as: .open, fromOutside: true) else { return .refused(notice?.words) }
        let started = await take.microphone?.value
        if !inFront, take.needsForeground, lastTake == take.first { return .needsApp(after: take.first) }
        if let refusal = take.refusal { return .refused(refusal) }
        guard take.requiredActivity?.isPresent == true else { return .refused(VoiceActivity.lost) }
        return started == true ? .heard : .refused("The voice line closed before I could open the microphone.")
    }

    private func keepOpen() {
        guard let take else { return }
        phase = .open
        _ = showActivity(for: take, required: false)
        resolveWords(take)
        readyToListen(take)
    }

    func finish() {
        guard let take else { return }
        speaker.dismiss()
        take.wasHeld = phase == .held
        phase = .answering
        holdBackground()
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        close(take, as: .sent)
    }

    private func cancel() {
        guard let take else { return }
        phase = .answering
        words = ""
        close(take, as: .discarded)
        if finishing.count == 1 { playback.resume() }
    }

    func leave(_ reason: String) {
        output.stop()
        guard phase != .closed else { return }
        isInterrupted = true
        clearAnswer()
        phase = .answering
        if let take {
            holdBackground()
            close(take, as: .kept(reason))
        }
        settleAnswers()
    }

    func leavePlace() {
        returnsTo = nil
        interruptedPlace = nil
        let reason = "The conversation changed before these words were sent."
        for take in finishing where take.ending == .sent { take.ending = .kept(reason) }
        leave(reason)
    }
}
