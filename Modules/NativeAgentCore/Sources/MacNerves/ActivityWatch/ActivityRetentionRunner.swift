import Foundation
import PersistenceCore
// Blueprint: | `ActivityRetentionRunner.swift` | `ActivityRetentionRunner`: checked prune cadence; unavailable state pauses cleanup; completion is durable |

public struct ActivityRetentionRunner: Sendable {
    public static let defaultInterval: TimeInterval = 6 * 3600

    private struct Cadence: Codable, Sendable, Equatable {
        let last_run_at: Double
    }
    private let saved: Kept<Cadence?>

    public init(dataRoot: URL) {
        let url = ActivityWatchPaths.retentionStateURL(dataRoot: dataRoot)
        saved = .at(url, empty: nil, form: .json([.sortedKeys]) { cadence in
            guard cadence?.last_run_at.isFinite == true else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
            }
        })
    }

    public func nextRunDelay(now: Double = Date().timeIntervalSince1970) throws -> TimeInterval {
        guard let last = try lastRunAt(), last <= now,
              last + Self.defaultInterval > now else { return 0 }
        return last + Self.defaultInterval - now
    }

    public func lastRunAt() throws -> Double? { try saved.read()?.last_run_at }

    @concurrent public func runIfDue(
        store: ActivitySpanStore,
        policy: ActivityPolicy,
        now: Double = Date().timeIntervalSince1970
    ) async throws {
        guard try nextRunDelay(now: now) == 0 else { return }
        let retention = Double(max(1, policy.retentionDays)) * 86_400
        try await store.prune(olderThan: retention, now: now)
        try recordRun(at: now)
    }

    public func recordRun(at timestamp: Double) throws {
        try saved.edit { $0 = Cadence(last_run_at: timestamp) }
    }
}
