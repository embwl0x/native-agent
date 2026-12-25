import AVFoundation
import Foundation
import NativeAgentShared
import UIKit
// Blueprint: | `VoiceLine+Interruptions.swift` | What takes the voice line from the user: a call or another app, iOS restarting its audio, headphones going, the screen left during a hold. The words so far are kept, and on iOS 27 an open line a call ended opens again when the system says it may |

extension VoiceLine {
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
                if phase == .open, let conversation, let take {
                    returnsTo = (conversation, take.pairing, take.requiredActivity != nil)
                }
                interrupted()
            },
            center.addObserver(of: session, for: .resumptionRecommendation) { [weak self] message in
                guard let self, let resume = returnsTo else { return }
                returnsTo = nil
                let store = ChatStore.shared
                guard message.recommendation == .shouldResume, take == nil, VoicePermission.isGiven,
                      resume.pairing == store.currentPairing, resume.place == store.queueSessionKey(store.selectedSessionID) else { return }
                listen(as: .open, fromOutside: resume.outside)
            },
        ]
    }

    func lostRoute(_ reason: String, canResume: Bool = false) {
        if !canResume { returnsTo = nil }
        if phase == .open, let take {
            interruptedPlace = ReadingPlace(pairing: take.pairing, session: take.session ?? ChatStore.shared.speechDestination)
        }
        leave(reason)
    }

    private func interrupted() { lostRoute("Something else took the microphone before these words were sent.", canResume: true) }
}
