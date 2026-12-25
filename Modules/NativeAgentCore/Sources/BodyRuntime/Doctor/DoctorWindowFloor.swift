import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `DoctorWindowFloor.swift` | Resolve the measurement floor of the running build |

struct DoctorMeasurementWindow: Sendable {
    let floor: Date
    let describedAs: String
}

enum DoctorWindowFloor {
    static func unread(root: URL, id: String, title: String) -> CheckResult {
        .unread(source: root.appendingPathComponent(NativeAgentBuildIdentity.launchStampFilename).path, id: id, title: title,
            detail: "No usable build_launch.json stamp for the running build; its window cannot be measured.",
            recovery: "Quit and reopen NativeAgent, then press Run checks in Diagnostics.")
    }

    static func resolve(root: URL, now: Date) -> DoctorMeasurementWindow? {
        guard let launched = try? NativeAgentBuildIdentity.current.firstLaunch(root: root, at: now) else { return nil }
        let horizon = now.addingTimeInterval(-ExperienceStore.detailHorizon)
        let floor = max(launched, horizon)
        let words = launched >= horizon
            ? "since this build first launched at \(NativeTimestampFormat.plainZulu(launched))"
            : "over the evidence kept since \(NativeTimestampFormat.plainZulu(floor)) (this build first launched at \(NativeTimestampFormat.plainZulu(launched)))"
        return DoctorMeasurementWindow(floor: floor, describedAs: words)
    }
}
