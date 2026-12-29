import AVFoundation
import Foundation
import NativeAgentShared
import Observation
import UIKit
// Blueprint: | `VoiceLine.swift` | The phone's one voice line: every press comes through here, a hold says one thing and letting go sends it, a tap keeps the line open, a press while it listens ends it, a tap while I answer turns it off and a hold then asks the next thing, sliding away cancels, and whatever interrupts it keeps what was said as the unsent message |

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
    @ObservationIgnored weak var transcript: MobileTranscriptHandle?
    @ObservationIgnored var take: VoiceTake?
    var finishing: [VoiceTake] = []
    @ObservationIgnored var carrying: Task<Void, Never>?
    var carried = 0
    @ObservationIgnored var conversation: String?
    @ObservationIgnored var saying: Task<Void, Never>?
    var paused: Paused?
    var permission: Task<Void, Never>?
    @ObservationIgnored var pauses: [NotificationCenter.ObservationToken] = []
    @ObservationIgnored var following: [Task<Void, Never>] = []
    @ObservationIgnored var activity: VoiceActivity?
    @ObservationIgnored var lastTake: UUID?
    @ObservationIgnored var heardAt: ContinuousClock.Instant?
    @ObservationIgnored var silencedIn: Duration?
    @ObservationIgnored var background: BackgroundTime?
    @ObservationIgnored var backgroundIsSpent = false
    @ObservationIgnored var cannotSpeak = false
    @ObservationIgnored var toldVoice: String?
    @ObservationIgnored private var touch: (at: ContinuousClock.Instant, take: VoiceTake?, off: Bool)?
    @ObservationIgnored private var hold: Task<Void, Never>?

    var agentName: String { iCloudSyncEngine.shared.agentDisplayName }

    var operation: PhoneVoiceAttributes.Operation? {
        switch phase {
        case .closed: return paused != nil || output.isSpeaking ? .stopVoice : nil
        case .answering: return .stopVoice
        case .held: return .finish
        case .open:
            guard let question, question.sounded else { return .finish }
            if case .ended = question.progress { return .finish }
            return .stopVoice
        }
    }

    var holdingAnswer: Bool { touch?.off == true && hold != nil }

    func owns(_ take: VoiceTake) -> Bool { phase != .closed && lastTake == take.first }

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
            speaker.endReading()
            if output.isSpeaking { output.stop() } else { settleAnswers() }
        }
        playback.onCut = { [weak self] cut in
            guard let place = self?.output.place ?? self?.question?.place else { return }
            ChatStore.shared.stoppedReading(cut, in: place)
        }
        playback.onProgress = { [weak self] cut in
            guard let place = self?.output.place ?? self?.question?.place else { return }
            ChatStore.shared.stoppedReading(cut, in: place, pending: false)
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
        let at = ContinuousClock.now
        touch = (at, nil, false)
        switch operation {
        case nil: touch?.take = listen(as: .held, from: box)
        case .finish: touch?.take = take
        case .stopVoice:
            if paused != nil { return turnOff() }
            touch = (at, take, true)
            speaker.dismiss()
            playback.hold()
            hold = Task {
                do { try await Task.sleep(for: Self.shortestSpeech) } catch { return }
                guard touch?.at == at else { return }
                guard UIApplication.shared.applicationState == .active else { return release(away: true) }
                hold = nil
                if let take, touch?.take === take {
                    phase = .held
                } else if take == nil {
                    touch?.take = listen(as: .held, from: box)
                    if touch?.take == nil {
                        touch?.off = false
                        resumeAfterPress()
                    }
                }
            }
        }
    }

    func release(away: Bool) {
        guard let (at, pressed, off) = touch else { return }
        let pending = holdingAnswer
        endTouch()
        if pending {
            if !away { turnOff() } else { resumeAfterPress() }
            return
        }
        guard let pressed, pressed === take else { return }
        switch phase {
        case .open: if !away { finish() }
        case .held:
            if away { return cancel() }
            if !off, at.duration(to: .now) < Self.shortestSpeech { keepOpen() } else { finish() }
        case .closed, .answering: break
        }
    }

    private func endTouch() {
        hold?.cancel()
        hold = nil
        touch = nil
        isSlidAway = false
    }

    private func resumeAfterPress() {
        if let take {
            resolveWords(take)
            if take.passage.isEmpty && !take.isHearing { playback.resume() }
        } else if output.isSpeaking || finishing.isEmpty { playback.resume() }
        settleAnswers()
    }

    func touchWasTaken() {
        guard let at = touch?.at else { return }
        Task {
            guard touch?.at == at else { return }
            if holdingAnswer { return release(away: true) }
            let pressed = touch?.take
            endTouch()
            if let pressed, pressed === take, phase == .held {
                leave("The press was interrupted before these words were sent.")
            }
        }
    }

    @discardableResult
    func sayOneMessage(from box: ChatBox, replyingTo reply: InHand? = nil) -> Bool {
        guard operation == nil, touch == nil, permission == nil, !ChatSample.isOn else { return false }
        if let reply, let held = box.draft.inHand, held != reply { return false }
        return listen(as: .held, from: box, replyingTo: reply) != nil || permission != nil || notice != nil
    }

    func tap(from box: ChatBox? = nil) {
        switch operation {
        case .finish: finish()
        case .stopVoice: turnOff()
        case nil: listen(as: .open, from: box)
        }
    }

    private func turnOff() {
        notice = nil
        interruptedPlace = nil
        leave("You turned voice off before these words were sent.", cutIn: true)
    }

    func pressFromOutside(_ step: VoicePress.Step) async -> VoicePress.Answer {
        let inFront: Bool
        switch step {
        case .press:
            if operation != nil {
                tap()
                return .heard
            }
            inFront = UIApplication.shared.applicationState == .active
        case .foreground(let previous):
            guard operation == nil, lastTake == previous else { return .refused("Another press took the microphone.") }
            inFront = true
        }
        guard inFront || VoicePermission.isGiven && ChatStore.shared.currentPairing != nil else {
            return .needsApp(after: lastTake)
        }
        guard let take = listen(as: .open, fromOutside: true) else {
            await permission?.value
            return .refused(notice?.words)
        }
        let started = await take.microphone?.value
        if !inFront, take.needsForeground, lastTake == take.first { return .needsApp(after: take.first) }
        if let refusal = take.refusal { return .refused(refusal) }
        guard take.requiredActivity?.isPresent == true else { return .refused(VoiceActivity.lost) }
        return started == true ? .heard : .refused("The voice line closed before I could open the microphone.")
    }

    private func keepOpen() {
        guard let take else { return }
        phase = .open
        offerActivity(for: take)
        resolveWords(take)
        readyToListen(take)
    }

    func finish() {
        guard let take else { return }
        speaker.dismiss()
        playback.hold()
        take.wasHeld = phase == .held
        phase = .answering
        holdBackground()
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        close(take, as: .sent)
        if speaksAnswers { offerActivity(for: take) }
    }

    private func cancel() {
        guard let take else { return }
        phase = .answering
        words = ""
        close(take, as: .discarded)
    }

    func leave(_ reason: String, cutIn: Bool = false, pause: Paused? = nil) {
        guard operation != nil else { return }
        hold?.cancel()
        hold = nil
        if let at = touch?.at { touch = (at, nil, false) }
        if output.isSpeaking { return output.stop(cutIn: cutIn) }
        paused = pause
        if let take {
            holdBackground()
            close(take, as: .kept(reason))
        }
        closeLine(cutIn: cutIn)
    }

    func leavePlace() {
        interruptedPlace = nil
        let reason = "The conversation changed before these words were sent."
        for take in finishing where take.ending == .sent { take.ending = .kept(reason) }
        leave(reason)
    }
}
