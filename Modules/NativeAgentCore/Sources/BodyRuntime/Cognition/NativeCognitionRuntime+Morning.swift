import Foundation
import MacNerves
import MindCore
import NativeAgentShared

// Blueprint: | `NativeCognitionRuntime+Morning.swift` | The user's day not yet met at the Mac: their first return after a night, kept in their rhythm once Today has been offered in the window or on the HUD card |

extension NativeCognitionRuntime {
    public func dayToMeet() async -> Date? {
        guard !isAdmissionClosed, MacPersonInput.presence().here else { return nil }
        let day = Calendar.current.startOfDay(for: now())
        if knownRhythm()?.met(day) == true { return nil }
        await rhythmPresenceChanged(here: true)
        guard !isAdmissionClosed, let value = knownRhythm(), !value.met(day), let began = value.beganAfterNight(on: day) else { return nil }
        if let turn = try? UserTurnStamp.read(dataRoot), turn.door == "chat", turn.at >= began.timeIntervalSince1970 {
            metDay(began)
            return nil
        }
        return began
    }

    public func metDay(_ began: Date) {
        guard var value = knownRhythm() else { return }
        value.metDay = began
        do {
            try value.save(dataRoot)
            rhythm.value = value
        } catch { reportRhythmFailure(error) }
    }
}
