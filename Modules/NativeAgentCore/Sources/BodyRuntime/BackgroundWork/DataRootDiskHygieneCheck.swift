import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
// Blueprint: | `DataRootDiskHygieneCheck.swift` | Record daily disk accounting completion, or its partial reading, after handling its notice |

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
        EventDeadlinePhysiology.storeAndFileEvents(
            paths: [],
            notifications: [.NSSystemTimeZoneDidChange, .NSSystemClockDidChange],
            loopId: loopId
        )
    }

    public func nextMeaningfulDeadline(after now: Date) async -> Date? {
        guard (try? todaysRun(at: now)) != nil else {
            return now.addingTimeInterval(60 * 60)
        }
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
    }

    public func tickOutcome() async -> LoopTickOutcome {
        do {
            return try await DurableFiles.withFileLock(marker) { () async throws -> LoopTickOutcome in
                try Task.checkCancellation()
                let now = Date()
                switch try todaysRun(at: now) {
                case "partial"?: return .notNeeded("disk accounting already ran today, partially: a scan bound was reached and the rest went uncounted")
                case .some: return .notNeeded("disk hygiene already ran today")
                case nil: break
                }
                let report = DataRootDiskHygiene.scan(dataRoot: dataRoot)
                guard !report.readFailed else {
                    return .failed(error: "Disk accounting incomplete; prior notice preserved and day still owed. "
                        + report.readFailures.joined(separator: "; "))
                }
                try Task.checkCancellation()
                guard await fileNotice(report) else {
                    return .failed(error: "Disk hygiene notice delivery failed; accounting remains owed.")
                }
                let partial = report.truncated || report.depthTruncated
                try DurableFiles.writeDataAtomicDurable(Data(((partial ? "partial:" : "completed:") + day(now)).utf8), to: marker)
                let counted = DataRootDiskHygiene.humanSize(report.totalBytes)
                guard report.tripped else {
                    guard !partial else {
                        return .skipped(reason: "disk accounting partial: a scan bound was reached after \(counted); "
                            + "the rest went uncounted and the prior notice was kept")
                    }
                    return .skipped(reason: "disk clean (\(counted))")
                }
                return .completed(result:
                    "disk hygiene flagged \(report.largeFiles.count) large file(s), "
                    + "\(report.largeDirectories.count) large director(ies), "
                    + (partial ? "partial accounting: a scan bound was reached after \(counted)" : "total \(counted)"))
            }
        } catch is CancellationError {
            return .skipped(reason: "disk hygiene cancelled")
        } catch {
            return .failed(error: "disk hygiene completion receipt: \(error.localizedDescription)")
        }
    }

    private func todaysRun(at date: Date) throws -> String? {
        let mark: String
        do { mark = try String(contentsOf: marker, encoding: .utf8) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        return ["completed", "partial"].first { mark == $0 + ":" + day(date) }
    }

    private func day(_ date: Date) -> String { NativeTimestampFormat.calendarDay(date) }
}
