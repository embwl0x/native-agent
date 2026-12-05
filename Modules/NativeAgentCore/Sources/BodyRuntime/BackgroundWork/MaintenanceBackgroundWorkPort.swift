import Foundation
import PersistenceCore
// Blueprint: | `MaintenanceBackgroundWorkPort.swift` | Maintenance, storage and backup effects |

public protocol MaintenanceBackgroundWorkPort: BackgroundWorkNotificationPort {
    func assistanceCard(dataRoot: URL, input: JSONValue) async throws -> AssistanceCardContent
    func backupDeadline(dataRoot: URL, input: JSONValue) async throws -> Double?
    func backupTrigger(dataRoot: URL, input: JSONValue) async throws -> BackupTrigger
    func diskStorageOwners(dataRoot: URL) -> [DiskStorageOwner]
    func runAutoDoctor(checks: SwiftNativeDoctorChecks, dataRoot: URL) async throws -> [CheckResult]
    var unavailableSkipPrefix: String { get }
    func offDiskBackupParent() -> URL
    func offDiskAutomaticBackups(in parent: URL) throws -> [(url: URL, date: Date)]
    func createOffDiskBackup(reason: String, dataRoot: URL, parent: URL, now: Date) async throws -> URL
}
