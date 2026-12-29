import Foundation
import NativeAgentShared
import MindCore
import PersistenceCore
// Blueprint: | `DreamArchiver.swift` | Rest aged dreams in place while holding the dream reservation |

public actor DreamArchiver {
    private let dataRoot: URL

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot
    }

    public func archiveOlderThan(daysOld: Int, now: Date = Date()) async throws -> Int {
        let calendar = DreamREMSchedule.localCalendar()
        guard daysOld >= 0,
              let cutoff = calendar.date(byAdding: .day, value: -daysOld, to: now),
              cutoff.timeIntervalSinceReferenceDate.isFinite else {
            throw NSError(domain: "DreamArchiver", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Dream archive age must be a representable nonnegative day count."])
        }
        let diary = dataRoot.appendingPathComponent("dream_diary", isDirectory: true)
        try FileManager.default.createDirectory(at: diary, withIntermediateDirectories: true)
        guard let reservation = try DreamRunReservation.acquire(at: diary.appendingPathComponent(".dream_run.lock")) else {
            throw DreamREMCycleError.underlying("dream settlement holds the diary; archival remains owed")
        }
        defer { reservation.release() }
        return try await MemoryStore.resolvedStorage(dataRoot: dataRoot).restDreams(before: DreamREMSchedule.todayKey(now: cutoff, calendar: calendar)) { text in
            DreamClaim.read(in: text).allSatisfy { $0.unavailable == nil }
        }
    }
}
