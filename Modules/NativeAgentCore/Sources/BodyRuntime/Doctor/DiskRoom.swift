import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `DiskRoom.swift` | `DiskRoom`: whether the disk the agent's data is on still has room for what it writes, read at launch and as turns come and go; too little is told to the agent once a day and named by Doctor and by a save that failed |

actor DiskRoom {
    static let shared = DiskRoom()
    private static let needed: Int64 = 1 << 30
    private var lastShortDay: String?

    static let remedy = "The disk is full. Free up space in System Settings → General → Storage."

    static func full(_ error: any Error) -> Bool {
        VolumeIO.isFull(error) { ($0 as? DatabaseError)?.resultCode == .SQLITE_FULL }
    }

    static func shortage(at root: URL) -> String? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let values = try? URL(fileURLWithPath: root.path, isDirectory: true).resourceValues(forKeys: keys) else { return nil }
        let known = [values.volumeAvailableCapacityForImportantUsage, values.volumeAvailableCapacity.map { Int64($0) }].compactMap { $0 }
        guard let free = known.max(), free < needed else { return nil }
        return "The disk my data is on has \(DataRootDiskHygiene.humanSize(free)) free. Below 1 GB a save can fail."
    }

    func observe(dataRoot: URL) async {
        await EventDeadlinePhysiology.refreshOnChanges(paths: [], notifications: [ChatCancelFlag.InFlightDidChange.name],
                                                       debounceDelay: .seconds(5)) { await self.weigh(dataRoot) }
    }

    private func weigh(_ root: URL) {
        guard let shortage = Self.shortage(at: root) else { return }
        let day = NativeTimestampFormat.plainZulu(Calendar.current.startOfDay(for: Date()))
        guard day != lastShortDay else { return }
        lastShortDay = day
        Attention.post(Happening(.body, subject: "disk", door: "stem", who: "self", words: shortage, once: "disk:short:" + day), dataRoot: root)
    }
}
