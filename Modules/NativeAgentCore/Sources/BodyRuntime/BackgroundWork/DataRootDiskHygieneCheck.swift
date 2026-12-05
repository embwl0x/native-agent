import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
// Blueprint: | `DataRootDiskHygieneCheck.swift` | Reserve the daily disk reading and deliver its notice |

/// Shared daily reservation prevents BGTask and in-app drivers from duplicating a scan.
/// The persisted day books local midnight; an unreserved day keeps the hourly failure retry.
public struct DataRootDiskHygieneCheck: EventDeadlineLoopRunner {
    public let loopId: String = "data_root_disk_hygiene"
    public let wake: OrganWake = .every(24 * 60 * 60)

    private let dataRoot: URL
    private let fileNotice: @Sendable (DiskHygieneReport) async -> Bool

    public init(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        fileNotice: @escaping @Sendable (DiskHygieneReport) async -> Bool
    ) {
        self.dataRoot = dataRoot
        self.fileNotice = fileNotice
    }

    private var marker: URL {
        dataRoot
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent("disk_hygiene_last_run")
    }

    public func physiologyEvents() -> AsyncStream<Void> {
        // Do not watch the reservation itself: a failed notice restores it,
        // and that self-write must not become an immediate retry loop.
        EventDeadlinePhysiology.storeAndFileEvents(
            paths: [],
            notifications: [.NSSystemTimeZoneDidChange, .NSSystemClockDidChange],
            loopId: loopId
        )
    }

    public func nextMeaningfulDeadline(after now: Date) async -> Date? {
        guard (try? String(contentsOf: marker, encoding: .utf8)) == NativeTimestampFormat.calendarDay(now) else {
            return now.addingTimeInterval(60 * 60)
        }
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
    }

    public func tickOutcome() async -> LoopTickOutcome {
        let now = Date()
        do {
            try FileManager.default.createDirectory(
                at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failed(error: "disk hygiene marker directory: \(error)")
        }
        let rollback: @Sendable () async -> Void
        switch await reserveOncePerPeriod(key: NativeTimestampFormat.calendarDay(now), at: marker) {
        case .alreadyReserved:
            return .notNeeded("disk hygiene already ran today")
        case .failed(let error):
            return .failed(error: "disk hygiene reservation: \(error)")
        case .reserved(_, let rb):
            rollback = rb
        }
        let report = DataRootDiskHygiene.scan(dataRoot: dataRoot)
        // A bound is not a transient read failure: consume the day and retain the partial findings.
        guard !report.readFailed else {
            await rollback()
            return .failed(error: "Disk accounting incomplete; prior notice preserved and day not consumed. "
                + report.readFailures.joined(separator: "; "))
        }
        guard await fileNotice(report) else {
            await rollback()
            return .failed(error: "disk hygiene notice delivery failed; reservation rolled back")
        }
        guard report.tripped else {
            return .skipped(reason: (report.truncated || report.depthTruncated ? "disk accounting partial (a bound was reached); prior notice kept; "
                : "") + "disk clean (\(DataRootDiskHygiene.humanSize(report.totalBytes)))")
        }
        return .completed(result:
            "disk hygiene flagged \(report.largeFiles.count) large file(s), "
            + "\(report.largeDirectories.count) large director(ies), "
            + "total \(DataRootDiskHygiene.humanSize(report.totalBytes))")
    }
}
