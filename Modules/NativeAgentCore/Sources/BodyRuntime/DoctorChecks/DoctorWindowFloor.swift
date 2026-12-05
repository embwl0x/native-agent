import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `DoctorWindowFloor.swift` | Resolve the measurement floor of the running build |

// The running build is measured from its first launch, across its relaunches; a replaced build's rows describe another build.

struct DoctorMeasurementWindow: Sendable {
    let floor: Date
    let describedAs: String
}

enum DoctorWindowFloor {
    /// Nil when the launch stamp does not name the running build, so no window can be certified for it.
    static func resolve(root: URL, now: Date) -> DoctorMeasurementWindow? {
        let identity = NativeAgentBuildIdentity.current
        guard let data = try? Data(contentsOf: root.appendingPathComponent(NativeAgentBuildIdentity.launchStampFilename)),
              let stamp = try? JSONSerialization.jsonObject(with: data) as? [String: Any], identity.sameBuild(as: stamp),
              let first = (stamp["firstLaunchedAt"] ?? stamp["writtenAt"]) as? String,
              let launched = TurnTraceEvent.parseISO8601(first), launched <= now else { return nil }
        let floor = max(launched, now.addingTimeInterval(-ExperienceStore.detailHorizon))
        return DoctorMeasurementWindow(floor: floor, describedAs: "since this build first launched at \(NativeTimestampFormat.plainZulu(floor))")
    }
}
