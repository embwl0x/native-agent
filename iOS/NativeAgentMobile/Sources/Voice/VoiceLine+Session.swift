import Foundation
import NativeAgentShared
import UIKit
// Blueprint: | `VoiceLine+Session.swift` | What holds a voice line up and is let go with it: message receiving, the conversation spoken in as the Mac is told it, time in the background for an answer, the audio route and the Live Activity iOS asks for while the microphone is open |

extension VoiceLine {
    func beginLine() {
        isInterrupted = false
        silencedIn = nil
        heardAt = nil
        checkVoice()
        iCloudBridge.shared.startForegroundReceiving()
        following = [Task { await followStatus() }, Task { await renewActivity() },
                     Task { await iCloudSyncEngine.shared.refreshLightweightSnapshots() }]
    }

    func closeLine() {
        guard phase != .closed else { return }
        phase = .closed
        preparation = nil
        for task in following { task.cancel() }
        following = []
        ChatStore.shared.voiceLine = nil
        clearAnswer()
        TalkTimings.shared.settle()
        speaks(in: nil)
        let ending = activity?.end()
        activity = nil
        if UIApplication.shared.applicationState != .active { iCloudBridge.shared.stopForegroundReceiving() }
        let held = background
        background = .invalid
        Task {
            do { try await audio.rest() }
            catch { NSLog("[VoiceLine] audio session deactivate failed: %@", error.localizedDescription) }
            await ending?.value
            if held != .invalid { UIApplication.shared.endBackgroundTask(held) }
        }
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
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "Voice answer") { [weak self] in
            guard let self else { return }
            backgroundIsSpent = true
            clearAnswer()
            landWhatWasHeard()
            settleAnswers()
            Task {
                await self.carrying?.value
                self.releaseBackground()
            }
        }
    }

    func releaseBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    func showActivity(for take: VoiceTake, required: Bool) -> Bool {
        if activity == nil {
            let state: PhoneVoiceAttributes.ContentState = required ? .opening(take.first.uuidString) : recordingState(take.first.uuidString)
            do {
                guard let shown = try VoiceActivity(agentName: agentName, state: state, required: required) else { return false }
                activity = shown
                shown.watch { [weak self, weak shown] in
                    guard let self, let shown, self.activity === shown else { return }
                    self.activity = nil
                    if self.take?.requiredActivity === shown { self.leave(VoiceActivity.lost) }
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

    private func recordingState(_ id: String) -> PhoneVoiceAttributes.ContentState {
        guard let liveSince else { return .opening(id) }
        return .init(take: id, operation: .finish, liveSince: liveSince, status: status)
    }

    var activityState: PhoneVoiceAttributes.ContentState? {
        guard let id = lastTake?.uuidString else { return nil }
        switch phase {
        case .closed: return nil
        case .held, .open: return recordingState(id)
        case .answering:
            return .init(take: id, operation: speaksAnswers ? .stopVoice : nil, liveSince: nil, status: status)
        }
    }

    func updateActivity() {
        guard let activity, let state = activityState else { return }
        activity.show(state)
    }

    private func renewActivity() async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            updateActivity()
        }
    }

    func endFromOutside(line: String, take: String, operation: PhoneVoiceAttributes.Operation) {
        guard let activity, activity.line == line, activity.isPresent,
              let state = activityState, state.take == take, state.operation == operation else { return }
        switch operation {
        case .finish: finish()
        case .stopVoice:
            isInterrupted = true
            stopAnswer(cutIn: true)
        }
    }
}
