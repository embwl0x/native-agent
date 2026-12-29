import Foundation
import NativeAgentShared
import UIKit
// Blueprint: | `VoiceLine+Session.swift` | What holds a voice line up and is let go with it: message receiving, the conversation spoken in as the Mac is told it, time in the background for an answer, the audio route and the Live Activity iOS asks for while the microphone is open |

extension VoiceLine {
    func beginLine() {
        silencedIn = nil
        heardAt = nil
        checkVoice()
        iCloudBridge.shared.startForegroundReceiving()
        following = [Task { await followStatus() },
                     Task { await iCloudSyncEngine.shared.refreshLightweightSnapshots() }]
    }

    func closeLine(cutIn: Bool = false) {
        clearAnswer(cutIn: cutIn)
        phase = .closed
        words = ""
        preparation = nil
        for task in following { task.cancel() }
        following = []
        TalkTimings.shared.settle()
        speaks(in: nil)
        if paused == nil {
            ChatStore.shared.voiceLine = nil
            activity?.end()
            activity = nil
        } else {
            updateActivity()
        }
        if UIApplication.shared.applicationState != .active { iCloudBridge.shared.stopForegroundReceiving() }
        if finishing.isEmpty, carried == 0 { releaseBackground() }
    }

    func speaks(in session: String?) {
        guard conversation != nil || session != nil else { return }
        conversation = session
        let earlier = saying
        saying = Task {
            await earlier?.value
            await BackgroundTime.hold("NativeAgent voice") {
                do { try await PhoneHand.shared.show(isLooking: PhoneHand.isInFront) }
                catch { NSLog("[VoiceLine] where the user speaks was not said: %@", error.localizedDescription) }
            }
        }
    }

    func holdBackground() {
        backgroundIsSpent = false
        guard background == nil else { return }
        background = BackgroundTime("Voice answer", application: .shared) { [weak self] in
            guard let self else { return }
            background = nil
            backgroundIsSpent = true
            if phase != .closed { clearAnswer() }
            landWhatWasHeard()
            settleAnswers()
        }
        if background?.active != true { background = nil }
    }

    func releaseBackground() {
        background?.end()
        background = nil
    }

    func offerActivity(for take: VoiceTake) {
        if activity != nil { updateActivity() }
        else { _ = showActivity(for: take, required: false) }
    }

    func showActivity(for take: VoiceTake, required: Bool) -> Bool {
        if activity == nil {
            let initial: PhoneVoiceAttributes.ContentState? = required ? .opening(take.first.uuidString) : activityState
            guard let state = initial else { return false }
            do {
                guard let shown = try VoiceActivity(agentName: agentName, state: state, required: required) else { return false }
                activity = shown
                shown.watch { [weak self, weak shown] in
                    guard let self, let shown, self.activity === shown else { return }
                    self.activity = nil
                    if self.paused != nil || self.take?.requiredActivity === shown { self.leave(VoiceActivity.lost) }
                }
            } catch {
                notice = Notice(words: error.localizedDescription)
                return false
            }
        }
        guard let activity, activity.isPresent else {
            notice = Notice(words: "The Live Activity closed before I could open the microphone.")
            return false
        }
        if required { take.requiredActivity = activity }
        return true
    }

    var activityState: PhoneVoiceAttributes.ContentState? {
        guard let id = lastTake?.uuidString, let operation else { return nil }
        let target: String
        if paused != nil { target = id + "/paused" }
        else if let question, phase == .open || question.id != id { target = id + "/" + question.id }
        else { target = id }
        return .init(take: target, operation: operation, liveSince: liveSince, status: status, paused: paused != nil ? true : nil)
    }

    func updateActivity() {
        guard let activity, let state = activityState else { return }
        activity.show(state)
    }

    func endFromOutside(line: String, take: String, operation: PhoneVoiceAttributes.Operation) {
        guard let activity, activity.line == line, activity.isPresent,
              let state = activityState, state.take == take, state.operation == operation else { return }
        tap()
    }
}
