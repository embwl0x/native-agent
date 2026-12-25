import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `VoiceLine+Handoff.swift` | The open line and its Live Activity speak from the same question, the saved send and the audio actually left to play |

extension VoiceLine {
    enum Delay: Equatable {
        case disconnected, reconnecting, uncertain, held, unsent

        var words: String {
            switch self {
            case .disconnected: "I’ve lost the connection."
            case .reconnecting: "I’m waiting for iCloud."
            case .uncertain: "I can’t tell if that reached your Mac."
            case .held: "I need your help in Chat to send that."
            case .unsent: Question.unsent
            }
        }
    }

    struct Standing {
        let line: String
        var cue: VoiceLineSpeaker.Cue?
        var delay: Delay?
        var needsUser = false
    }

    private var disconnected: Bool {
        NetworkPathObserver.shared.isOffline == true || PhoneHand.shared.standing == .missing || iCloudBridge.shared.accountFailure != nil
    }

    var standing: Standing {
        let store = ChatStore.shared
        guard let question else {
            return disconnected ? Standing(line: "Waiting for a connection", delay: .disconnected) : Standing(line: "Listening")
        }
        var waiting: String? { client?.interruption?.line }
        switch question.progress {
        case .saving: return Standing(line: "Saving your words")
        case .ended(let outcome, let pending):
            let line = disconnected ? "Waiting for a connection" : outcome.words ?? "Listening"
            if pending { return Standing(line: line, cue: outcome.words.map(VoiceLineSpeaker.Cue.words) ?? .released) }
            return Standing(line: line, delay: disconnected ? .disconnected : nil)
        case .silent, .final: return Standing(line: "Answering")
        case .taken, .growing:
            if playback.isSpeaking { return Standing(line: "Answering", delay: disconnected ? .disconnected : nil) }
            if disconnected { return Standing(line: "Mac received it · Reconnecting", delay: .disconnected) }
            if question.progress == .taken { return Standing(line: waiting ?? "Your Mac has it", cue: .taken) }
            return Standing(line: waiting ?? "Waiting for the rest")
        case .saved: break
        case .waiting:
            return disconnected ? Standing(line: "Delivery unconfirmed", delay: .uncertain) : Standing(line: waiting ?? "Waiting for your Mac")
        }
        let send = store.outgoingSend(question.id)
        if let send {
            if send.isHeldBack || send.isSetDown { return Standing(line: "Stopping", needsUser: true) }
            if let stop = send.stopped, store.needsUser(stop) {
                let delay: Delay = send.deliveryUnconfirmed ? .uncertain : .unsent
                return Standing(line: delay.words, delay: delay, needsUser: true)
            }
            for earlier in store.outgoing.prefix(while: { $0.id != send.id })
                where send.reached == .waiting && earlier.sessionID == send.sessionID && store.canDeliverQueuedSend(earlier)
                && earlier.pull == nil && (earlier.reached == .waiting || earlier.reached == .leaving) {
                guard let stop = earlier.stopped, stop.holdsThoseBehind else { continue }
                if store.needsUser(stop) { return Standing(line: "Waiting for you in Chat", delay: .held, needsUser: true) }
                return Standing(line: "Saved here · Waiting for iCloud", delay: disconnected ? .disconnected : .reconnecting)
            }
        }
        if disconnected || send?.stopped != nil {
            if let send, send.reached != .waiting { return Standing(line: "Delivery unconfirmed", delay: .uncertain) }
            return Standing(line: "Saved here · Waiting for iCloud", delay: disconnected ? .disconnected : .reconnecting)
        }
        if send?.reached == .accepted { return Standing(line: waiting ?? "Waiting for your Mac") }
        if send?.reached == .leaving { return Standing(line: "Checking delivery") }
        return Standing(line: waiting ?? "Saved on this iPhone", cue: .saved)
    }

    var status: String {
        switch phase {
        case .closed: return ""
        case .held, .open:
            guard liveSince != nil else { return "Opening the microphone" }
            if let preparation { return preparation }
            if phase == .held { return "Listening" }
            guard ready else { return "Getting ready" }
        case .answering:
            if !finishing.isEmpty || carried > 0 { return "Finishing your words" }
        }
        return standing.line
    }

    var speaksAnswers: Bool { !isInterrupted && iCloudSyncEngine.shared.voicePreference?.quiet == false && !cannotSpeak }

    func checkVoice() {
        cannotSpeak = false
        guard iCloudSyncEngine.shared.voicePreference?.quiet != true else { return }
        do { _ = try MobileReplyVoice.chosen() }
        catch { lostVoice(error) }
    }

    func lostVoice(_ error: any Error) {
        cannotSpeak = true
        stopAnswer()
        let reason = error.localizedDescription
        guard toldVoice != reason else { return }
        toldVoice = reason
        notice = Notice(words: "My answers are in the conversation, not spoken. \(reason)")
    }

    func voicePreferenceChanged() {
        let silent = iCloudSyncEngine.shared.voicePreference?.quiet != false
        if silent { output.stop() }
        guard phase != .closed else { return }
        checkVoice()
        if silent { stopAnswer() }
    }

    func signalHandoff() {
        if question?.progress == .saved, phase == .answering || disconnected { play(.saved); return }
        if let cue = standing.cue { play(cue) }
    }

    @discardableResult
    private func play(_ cue: VoiceLineSpeaker.Cue) -> Bool {
        guard speaksAnswers, question?.aloud != false, !backgroundIsSpent, playback.isIdle,
              phase == .open && ready || phase == .answering && cue == .saved else { return false }
        if let question, question.place.pairing != ChatStore.shared.currentPairing { return false }
        if let take {
            guard !take.isHearing, take.passage.isEmpty, take.requiredActivity?.isPresent != false,
                  take.pairing == ChatStore.shared.currentPairing else { return false }
        }
        do {
            try speaker.play(cue)
            return true
        } catch {
            notice = Notice(words: error.localizedDescription)
            return false
        }
    }

    func readyToListen(_ take: VoiceTake) {
        let store = ChatStore.shared
        guard !ready, self.take === take, phase == .open, take.listener != nil, liveSince != nil,
              store.isRestored, !store.isSwitchingSession, store.currentPairing == take.pairing else { return }
        if store.selectedSessionID == nil { store.bindConversation() }
        guard let session = store.selectedSessionID else { return }
        if take.session == ChatStore.nilQueueSessionKey {
            take.session = session
            speaks(in: session)
        }
        guard session == take.session else { return }
        ready = true
        guard !take.hasSpoken, standing.delay == nil, speaksAnswers else { return }
        if interruptedPlace == ReadingPlace(pairing: take.pairing, session: session) {
            if play(.words("The line was interrupted. I’m listening again.")) { interruptedPlace = nil }
        } else {
            play(.ready)
        }
    }

    private var canPlace: Bool {
        guard phase == .open, !ready else { return false }
        let store = ChatStore.shared
        return store.isRestored && !store.isSwitchingSession && (store.selectedSessionID != nil
            || store.openingConversation != nil || ConversationShelf.shared.isBeforeFirstWords)
    }

    func followStatus() async {
        var told: Delay?
        var lastQuestion: String?
        var lastState: VoiceActivity.State?
        var wasDisconnected = false
        for await _ in Observations({ [self] in
            (status, canPlace, ready, question?.id, speaksAnswers, playback.isHeld, speaker.isPlayingCue)
        }) {
            guard !Task.isCancelled, phase != .closed else { return }
            if canPlace, let take { readyToListen(take) }
            let now = standing
            let delay = phase == .open && ready && speaksAnswers ? now.delay : nil
            if let told, delay != told { speaker.dismiss(told.words) }
            if playback.isIdle, !speaker.isPlayingCue, question == nil || !playback.isHeld {
                if case .ended(let outcome, true) = question?.progress, let cue = now.cue {
                    question?.progress = .ended(outcome, pending: false)
                    play(cue)
                } else {
                    if let delay, delay != told || lastQuestion != question?.id {
                        if delay != .disconnected || !wasDisconnected { play(.words(delay.words)) }
                    }
                    told = delay
                    lastQuestion = question?.id
                    wasDisconnected = ready && disconnected
                }
            }
            if let state = activityState, lastState != state {
                lastState = state
                activity?.show(state)
            }
            settleAnswers()
        }
    }
}
