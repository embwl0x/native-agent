import Foundation
import PersistenceCore
// Blueprint: | `MaintenanceBackgroundWorkPort.swift` | Maintenance, storage and backup effects |

public protocol MaintenanceBackgroundWorkPort: BackgroundWorkNotificationPort {
    func assistanceCard(dataRoot: URL, input: JSONValue) async throws -> AssistanceCardContent
    func backupDeadline(dataRoot: URL, input: JSONValue) async throws -> Double?
    func backupTrigger(dataRoot: URL, input: JSONValue) async throws -> BackupTrigger
    func diskStorageOwners(dataRoot: URL) -> [DiskStorageOwner]
    func runAutoDoctor(checks: DoctorChecks, dataRoot: URL) async throws -> [CheckResult]
    func offDiskBackupParent() -> URL
    func offDiskCopies(in parent: URL) throws -> OffDiskCopyReading
    func createOffDiskBackup(reason: String, dataRoot: URL, parent: URL, now: Date) async throws -> URL
}
