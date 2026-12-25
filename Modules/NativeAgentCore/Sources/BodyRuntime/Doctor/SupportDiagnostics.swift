import Foundation
import NativeAgentShared
// Blueprint: | `SupportDiagnostics.swift` | support diagnostics read model |

public struct SupportDiagnostics: Codable, Hashable, Sendable {
    public var app: String
    public var version: String
    public var doctorStatus: String?
    public var generatedAt: String

    public static func read(reusingChecks checks: [CheckResult]?) async -> SupportDiagnostics {
        let doctorStatus: String
        if let checks {
            doctorStatus = DoctorReadout.supportSnapshotOfflineRollup(checks)
        } else {
            let statuses = await makeDoctorChecks().runAll().map(\.status)
            doctorStatus = DoctorReadout.doctorRollup(statuses)
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        return SupportDiagnostics(
            app: "NativeAgent",
            version: version,
            doctorStatus: doctorStatus,
            generatedAt: NativeTimestampFormat.plainZulu(Date())
        )
    }
}
