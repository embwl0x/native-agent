import Foundation
import PersistenceCore
// Blueprint: | `DreamArchiver.swift` | Archive aged diary entries while holding the dream reservation |

public actor DreamArchiver {
    private let dataRoot: URL
    private let fm = FileManager.default

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot
    }

    public func archiveOlderThan(daysOld: Int = 14, now: Date = Date()) async throws -> Int {
        let diary = dataRoot.appendingPathComponent("dream_diary", isDirectory: true)
        guard daysOld >= 0,
              let cutoff = DreamREMSchedule.localCalendar().date(byAdding: .day, value: -daysOld, to: now),
              cutoff.timeIntervalSinceReferenceDate.isFinite else {
            throw NSError(domain: "DreamArchiver", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Dream archive age must be a representable nonnegative day count."])
        }
        let files = try FileBackedDreamDiary(dataRoot: dataRoot).discover(in: .active, matching: .dated)
        guard !files.isEmpty else { return 0 }
        guard let reservation = try DreamRunReservation.acquire(at: diary.appendingPathComponent(".dream_run.lock")) else {
            throw DreamREMCycleError.underlying("dream settlement holds the diary; archival remains owed")
        }
        defer { reservation.release() }
        let dateFmt = ISO8601DateFormatter()
        dateFmt.formatOptions = [.withFullDate]
        var moved = 0
        for file in files where file.name.hasSuffix(".md") {
            let name = file.name
            let stem = file.stem
            guard let dateStr = file.day else { continue }
            guard let parsed = dateFmt.date(from: dateStr) else { continue }
            if parsed >= cutoff { continue }
            let year = String(dateStr.prefix(4))
            let archiveDir = diary.appendingPathComponent("archive", isDirectory: true)
                .appendingPathComponent(year, isDirectory: true)
            if !fm.fileExists(atPath: archiveDir.path) {
                try fm.createDirectory(at: archiveDir, withIntermediateDirectories: true)
            }
            let src = diary.appendingPathComponent(name)
            // Unreadable claim sections remain active for repair regardless of age.
            let content = try String(contentsOf: src, encoding: .utf8)
            guard DreamClaim.read(in: content).allSatisfy({ $0.unavailable == nil }) else { continue }
            var dst = archiveDir.appendingPathComponent(name)
            if fm.fileExists(atPath: dst.path) {
                if try Data(contentsOf: src) == Data(contentsOf: dst) {
                    try fm.removeItem(at: src)
                    moved += 1
                    continue
                }
                // Retain restored and archived copies under the same original date without replacing writing.
                dst = archiveDir.appendingPathComponent("\(stem)_\(UUID().uuidString).md")
            }
            try fm.moveItem(at: src, to: dst)
            moved += 1
        }
        return moved
    }
}
