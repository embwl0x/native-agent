import Foundation
import PersistenceCore
// Blueprint: | `MaintenanceBackgroundWorkPort.swift` | Maintenance, storage and backup effects |

public protocol MaintenanceBackgroundWorkPort: BackgroundWorkNotificationPort {
    func assistanceCard(dataRoot: URL, input: JSONValue) async throws -> AssistanceCardContent
    func copyIsDue(dataRoot: URL, input: JSONValue) async throws -> Bool
    func diskStorageOwners(dataRoot: URL) -> [DiskStorageOwner]
    func runAutoDoctor(checks: DoctorChecks, dataRoot: URL) async throws -> [CheckResult]
}
