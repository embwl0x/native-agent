import Foundation
import NativeAgentShared
// Blueprint: | `VoiceLine+Carrying.swift` | Recognised words on their way with what recognition doubted in them: saved as unsent under one identity first, then the outgoing message in one step and the cue, in the order they were said, or left unsent with the reason |

extension VoiceLine {
    func carry(_ phrases: [SpeechPassage.Phrase], from take: VoiceTake, unsent reason: String? = nil) {
        let viewpoint = take.onset?.viewpoint
        take.onset = nil
        var exchange = take.sound.exchange(phrases, stopped: take.saidAt, held: take.ending == .sent)
        let store = ChatStore.shared
        let utterance = SpeechUtterance(phrases, isFinal: true), doubts = utterance.doubts
        let id = take.closingID ?? (take.hasSpoken ? UUID() : take.first)
        let draft = take.hasSpoken ? nil : store.takeDraft(id)
        take.hasSpoken = true
        if reason == nil, owns(take) {
            let previous = question?.place
            let pause = clearAnswer(cutIn: true)
            if holdingAnswer || !take.passage.isEmpty && self.take === take { playback.hold() }
            if !backgroundIsSpent, speaksAnswers || phase == .open {
                let place = ReadingPlace(pairing: take.pairing, session: take.session ?? store.speechDestination)
                question = Question(id: id.uuidString, place: place, reader: id.uuidString, aloud: speaksAnswers,
                                    pause: previous == place && speaksAnswers ? pause : nil)
            }
        }
        let spoken = UnsentSpeech(id: id, session: take.session ?? store.speechDestination, text: utterance.text,
                                  unsure: doubts.isEmpty ? nil : doubts.joined(separator: "\n"),
                                  evidence: doubts.isEmpty ? nil : utterance,
                                  reason: reason ?? "I closed before these words were sent.", pairing: take.pairing,
                                  draft: draft, isOnItsWay: reason == nil)
        store.keepUnsentSpeech(spoken)
        exchange.microphoneReady = take.microphoneReady
        if owns(take) { exchange.silenced = silencedIn }
        if spoken.isOnItsWay {
            take.microphoneReady = nil
            if owns(take) { silencedIn = nil }
        }
        let earlier = carrying
        carried += 1
        carrying = Task { [exchange] in
            await earlier?.value
            await deliver(spoken, exchange, viewpoint: viewpoint, requiring: take.requiredActivity)
            carried -= 1
            settleAnswers()
        }
    }

    private func deliver(_ spoken: UnsentSpeech, _ exchange: SpokenExchange, viewpoint: MessageViewpoint?, requiring activity: VoiceActivity?) async {
        let store = ChatStore.shared
        var sent = false
        defer {
            if !sent, question?.id == spoken.id.uuidString { finishAnswer(.unsent) }
        }
        await store.restored()
        do { try await store.checkpoint() }
        catch {
            return store.leaveUnsentSpeech(spoken.id, because: "This \(PhoneDevice.name) couldn't save your words: \(error.localizedDescription)")
        }
        guard spoken.isOnItsWay else { return }
        var exchange = exchange
        exchange.saved = .now
        guard activity?.allowsDelivery != false else { return store.leaveUnsentSpeech(spoken.id, because: VoiceActivity.lost) }
        guard let client else { return store.leaveUnsentSpeech(spoken.id, because: "I was not ready to send these words.") }
        var controls = ChatRuntimeControls.phone
        let aloud = question?.id == spoken.id.uuidString && question?.aloud == true && speaksAnswers
        controls.answerHeard = aloud ? true : nil
        if aloud { controls.heardTo = question?.pause?.cut.asking(spoken.id.uuidString) }
        guard case .accepted(let id) = store.sendUnsentSpeech(spoken.id, client: client, controls: controls, viewpoint: viewpoint) else { return }
        let run = id.uuidString
        sent = true
        TalkTimings.shared.began(run, quiet: !aloud, exchange: exchange)
        guard question?.id == run else { return TalkTimings.shared.settle() }
        question?.progress = .saved
        signalHandoff()
    }
}
