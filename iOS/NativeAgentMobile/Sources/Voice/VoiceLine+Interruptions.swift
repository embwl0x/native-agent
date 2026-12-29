import AVFoundation
import Foundation
import NativeAgentShared
import UIKit
// Blueprint: | `VoiceLine+Interruptions.swift` | What takes the voice line from the user: a call or another app, iOS restarting its audio, headphones going, the screen left during a hold. The words so far are kept, and only the same paused line with a surviving control can return after a call on iOS 27 |

extension VoiceLine {
    struct Paused {
        let take: UUID
        let place: ReadingPlace
        let generation: UInt64
    }

    func watchInterruptions() {
        let center = NotificationCenter.default
        if #available(iOS 27.0, *) {
            watchPauses(center)
        } else {
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                guard (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue else { return }
                Task { @MainActor in self?.interrupted() }
            }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.lostRoute("iOS restarted its audio before these words were sent.") }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in self?.lostRoute("Your headphones went away before these words were sent.") }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .held else { return }
                self.leave("NativeAgent left the screen before these words were sent.")
            }
        }
    }

    @available(iOS 27.0, *)
    private func watchPauses(_ center: NotificationCenter) {
        let session = AVAudioSession.sharedInstance()
        pauses = [
            center.addObserver(of: session, for: .didBecomeInactive) { [weak self] message in
                guard case .systemInterruption = message.deactivationResult, let self else { return }
                interrupted(canResume: true)
            },
            center.addObserver(of: session, for: .resumptionRecommendation) { [weak self] message in
                guard let self, let paused = self.paused else { return }
                let store = ChatStore.shared
                guard message.recommendation == .shouldResume, phase == .closed, paused.take == lastTake,
                      paused.generation == store.sessionSwitchGeneration, !store.isSwitchingSession,
                      paused.place.pairing == store.currentPairing, paused.place.session == store.queueSessionKey(store.selectedSessionID),
                      VoicePermission.isGiven, AVAudioSession.sharedInstance().isInputAvailable,
                      activity?.isPresent == true, listen(as: .open, fromOutside: true) != nil else {
                    return leave("Listening paused. Press again to talk.")
                }
            },
        ]
    }

    func lostRoute(_ reason: String, canResume: Bool = false) {
        var pause: Paused?
        if phase == .open, let take {
            let store = ChatStore.shared
            let place = ReadingPlace(pairing: take.pairing, session: take.session ?? store.speechDestination)
            interruptedPlace = place
            if canResume, !holdingAnswer, activity?.isPresent == true, conversation == place.session {
                pause = Paused(take: take.first, place: place, generation: store.sessionSwitchGeneration)
            }
        }
        leave(reason, pause: pause)
    }

    private func interrupted(canResume: Bool = false) {
        lostRoute("Something else took the microphone before these words were sent.", canResume: canResume)
    }
}
