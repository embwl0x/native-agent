import Foundation
import SenseCore
import PersistenceCore
// Blueprint: | `MaintenanceBackgroundWork+OffDiskBackup.swift` | Register protected off-disk backups |

extension MaintenanceBackgroundWork {
    public func makeOffDiskBackupLoop(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> some LoopRunner {
        OffDiskBackupRunner(port: port, period: 24 * 60 * 60, dataRoot: dataRoot)
    }
}
