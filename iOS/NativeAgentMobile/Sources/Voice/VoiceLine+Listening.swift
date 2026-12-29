import AVFoundation
import Foundation
import NativeAgentShared
import UIKit
// Blueprint: | `VoiceLine+Listening.swift` | One take from the press to its last word: its conversation and pairing held from the press, outside recording only with its Live Activity, recognition fed off the main actor, words carried at their pause on an open line and whole when a hold ends, takes landing in the order they were spoken |

extension VoiceLine {
    @discardableResult
    func listen(as next: Phase, from box: ChatBox? = nil, replyingTo reply: InHand? = nil, fromOutside: Bool = false) -> VoiceTake? {
        notice = nil
        let store = ChatStore.shared
        guard let pairing = store.currentPairing else {
            askForPairing()
            return nil
        }
        guard permission == nil else { return nil }
        guard VoicePermission.isGiven else {
            let generation = store.sessionSwitchGeneration
            permission = Task {
                let refusal = await VoicePermission.ask()
                permission = nil
                guard generation == store.sessionSwitchGeneration, pairing == store.currentPairing else { return }
                if let refusal { notice = Notice(words: refusal, opens: .settings) }
                else { notice = Notice(words: "Ready. Press again to speak.") }
            }
            return nil
        }
        let wasClosed = phase == .closed
        let take = VoiceTake(session: store.selectedSessionID, pairing: pairing)
        if fromOutside, !showActivity(for: take, required: true) { return nil }
        if let box {
            guard box.ready else {
                notice = Notice(words: "I’m still getting this message ready. Press again when it’s ready.")
                return nil
            }
            box.lift(for: take.first, replyingTo: reply)
        }
        output.stop()
        speaker.dismiss()
        ready = false
        self.take = take
        lastTake = take.first
        paused = nil
        phase = next
        if wasClosed { beginLine() }
        store.voiceLine = self
        liveSince = nil
        backgroundIsSpent = false
        words = ""
        preparation = nil
        releaseBackground()
        playback.hold()
        VoiceNoteBubble.stopPlayback()
        if next == .open { offerActivity(for: take) } else { updateActivity() }
        take.microphone = Task { await openMicrophone(take) }
        take.placing = Task { await place(take) }
        take.opening = Task { await openRecognition(take) }
        return take
    }

    private func askForPairing() {
        notice = Notice(words: iCloudSyncEngine.shared.pairingStore?.secretStorageError ?? "Pair this \(PhoneDevice.name) with your Mac, then talk to me.",
                        opens: .pairing)
        PhoneRoom.shared.toConversation { self.showsPairing = true }
    }

    private func openMicrophone(_ take: VoiceTake) async -> Bool {
        guard take.ending == nil else { return false }
        guard take.requiredActivity?.isPresent != false else {
            refuse(take, VoiceActivity.lost)
            return false
        }
        let started: Date
        do {
            started = try await audio.listen(into: take.sound, requiredLine: take.requiredActivity?.line, onLevel: { [weak self] rms in
                Task { @MainActor in self?.heardLevel(rms, in: take) }
            }, onError: { [weak self] error in
                Task { @MainActor in self?.stopped(take, by: error, lostAudio: true) }
            })
        } catch {
            guard take.ending == nil else { return false }
            take.needsForeground = take.requiredActivity?.isPresent == true && !(error is VoicePressUnheard)
            refuse(take, "The microphone could not start: \(error.localizedDescription)")
            return false
        }
        take.microphoneReady = take.began.duration(to: .now)
        if self.take === take {
            if take.requiredActivity?.isPresent == false {
                leave(VoiceActivity.lost)
            } else {
                liveSince = started
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
        return true
    }

    private func place(_ take: VoiceTake) async {
        let store = ChatStore.shared
        await store.restored()
        if take.session == nil { take.session = store.speechDestination }
        guard self.take === take else { return }
        if store.selectedSessionID == nil { store.setSelectedSessionID(store.openingConversation) }
        speaks(in: store.queueSessionKey(take.session))
    }

    private func openRecognition(_ take: VoiceTake) async {
        defer { take.prepared.continuation.finish() }
        guard await take.microphone?.value == true else { return }
        do {
            let listener = try await VoiceSound.recognizer(detectsPauses: true) { [weak self] language in
                Task { @MainActor in
                    guard let self, self.owns(take), take.listener == nil else { return }
                    self.preparation = "Getting \(language) ready on this \(PhoneDevice.name). I keep up to two minutes of what you say."
                }
            }
            await take.placing?.value
            if owns(take) { preparation = nil }
            guard !Task.isCancelled else { return await listener.cancel() }
            take.listener = listener
            take.hearing = Task { await hear(listener, in: take) }
            take.draining = Task { await feed(listener, from: take) }
            readyToListen(take)
        } catch {
            if owns(take) { preparation = nil }
            guard !Task.isCancelled else { return }
            stopped(take, by: SpeechListener.Failure("\(Self.reason(error)) What you said could not be kept."))
        }
    }

    private func feed(_ listener: SpeechListener, from take: VoiceTake) async {
        do { try await take.sound.hear(with: listener) } catch { stopped(take, by: error) }
    }

    private func heardLevel(_ rms: Float, in take: VoiceTake) {
        guard self.take === take else { return }
        let step = (min(1, rms * 16) * 10).rounded() / 10
        if step != level { level = step }
    }

    private func hear(_ listener: SpeechListener, in take: VoiceTake) async {
        for await event in listener.events {
            switch event {
            case .heard(let phrase, let finalThrough):
                take.passage.hear(phrase, finalThrough: finalThrough)
                if take.ending != nil, phrase.isFinal || take.closingID == nil, finishing.contains(where: { $0 === take }) { keepClosingWords(take) }
                if owns(take) { words = take.passage.words }
                if self.take === take, !take.passage.isEmpty { quietAnswer() }
            case .sound(true, _):
                take.isHearing = true
                if take.ending == nil { take.saidAt = nil }
                if self.take === take { quietAnswer() }
            case .sound(false, let at):
                take.isHearing = false
                take.endpoint = max(take.endpoint, at)
                if take.ending == nil { take.saidAt = .now }
            case .analyzed(let through): take.passage.analyzed(through: through)
            case .failed(let error):
                stopped(take, by: error)
                return
            case .finished:
                take.passage.finish()
            }
            if self.take === take {
                if take.onset == nil, take.isHearing || !take.passage.isEmpty {
                    take.onset = .init(viewpoint: transcript?.viewpoint)
                }
                if phase == .open { resolveWords(take) }
            }
        }
    }

    private func quietAnswer() {
        speaker.dismiss()
        if playback.isSpeaking { heardAt = .now }
        playback.hold()
    }

    func resolveWords(_ take: VoiceTake) {
        guard !holdingAnswer, finishing.isEmpty, !take.isHearing else { return }
        if let last = take.passage.phrases.last, take.passage.phrases.allSatisfy(\.isFinal) { take.endpoint = max(take.endpoint, last.end) }
        guard take.passage.isSettled(through: take.endpoint) else { return }
        let said = take.passage.take(through: take.endpoint)
        if !SpeechPassage.words(said).isEmpty {
            carry(said, from: take)
            take.saidAt = nil
            words = take.passage.words
        } else if take.passage.isEmpty {
            take.onset = nil
            take.saidAt = nil
            playback.resume()
        }
    }

    private func refuse(_ take: VoiceTake, _ words: String) {
        take.refusal = words
        if UIApplication.shared.applicationState != .background { notice = Notice(words: words) }
        if self.take === take { phase = .answering }
        close(take, as: .discarded)
    }

    private static func reason(_ error: any Error) -> String {
        (error as? SpeechListener.Failure)?.errorDescription ?? "Speech recognition stopped: \(error.localizedDescription)"
    }

    private func stopped(_ take: VoiceTake, by error: any Error, lostAudio: Bool = false) {
        let reason = Self.reason(error)
        take.hasFailed = true
        if self.take === take {
            if lostAudio { lostRoute(reason) } else { leave(reason) }
            return
        }
        guard let ending = take.ending, ending != .discarded, ending == .sent || take.passage.isEmpty else { return }
        take.ending = .kept(reason)
    }

    func close(_ take: VoiceTake, as ending: VoiceTake.Ending) {
        guard take.ending == nil else { return }
        if take.onset == nil, ending != .discarded { take.onset = .init(viewpoint: transcript?.viewpoint) }
        take.ending = ending
        take.microphone?.cancel()
        if ending == .sent { take.saidAt = .now }
        if self.take === take {
            self.take = nil
            liveSince = nil
            isSlidAway = false
            level = 0
        }
        if ending == .discarded {
            take.stopPreparing()
            take.draining?.cancel()
        }
        let earlier = finishing.last?.settling
        finishing.append(take)
        keepClosingWords(take)
        take.settling = Task { await settle(take, after: earlier) }
    }

    private func keepClosingWords(_ take: VoiceTake) {
        guard take.ending != .discarded else { return }
        let text = take.passage.words, store = ChatStore.shared
        if let id = take.closingID {
            if text.isEmpty { store.discardUnsentSpeech(id) }
            else { store.editUnsentSpeech(id, text: text); return }
            take.closingID = nil
        }
        guard !text.isEmpty else { return }
        let id = take.hasSpoken ? UUID() : take.first
        take.closingID = id
        store.keepUnsentSpeech(UnsentSpeech(id: id, session: take.session ?? store.speechDestination, text: text,
            reason: "I stopped before I could finish listening.", pairing: take.pairing, isOnItsWay: true))
    }

    private func settle(_ take: VoiceTake, after earlier: Task<Void, Never>?) async {
        _ = await take.microphone?.value
        await audio.closeMicrophone(take.sound)
        take.sound.end()
        for await _ in take.prepared.stream {}
        await take.draining?.value
        if take.ending == .discarded { await take.listener?.cancel() } else { await take.listener?.finish() }
        await take.hearing?.value
        await earlier?.value
        land(take)
        if let open = self.take, phase == .open { resolveWords(open) }
        settleAnswers()
    }

    func landWhatWasHeard() {
        for take in finishing where take.ending != .discarded {
            take.hasFailed = true
            take.ending = .kept(take.listener == nil ? "iOS stopped me before speech recognition was ready, so what you said could not be kept."
                : "iOS stopped me before I had heard all of this, so it was not sent.")
            take.stopPreparing()
            land(take)
            Task { await take.listener?.cancel() }
        }
    }

    private func land(_ take: VoiceTake) {
        guard finishing.contains(where: { $0 === take }) else { return }
        defer { if !take.hasSpoken { ChatStore.shared.returnDraft(take.first) } }
        finishing.removeAll { $0 === take }
        if let id = take.closingID { ChatStore.shared.discardUnsentSpeech(id) }
        let said = take.passage.phrases, isWordless = take.passage.words.isEmpty
        if owns(take) { words = "" }
        switch take.ending {
        case .sent?:
            if !isWordless {
                carry(said, from: take)
            } else if owns(take), take.wasHeld, take.refusal == nil {
                notice = Notice(words: "I didn't hear any words, so nothing was sent.")
            }
        case .kept(let reason)?:
            if !isWordless { carry(said, from: take, unsent: reason) } else if take.hasFailed, lastTake == take.first { notice = Notice(words: reason) }
        case .discarded?, nil: break
        }
        if owns(take), phase == .answering, !holdingAnswer, finishing.isEmpty, speaksAnswers, !backgroundIsSpent { playback.resume() }
    }
}
