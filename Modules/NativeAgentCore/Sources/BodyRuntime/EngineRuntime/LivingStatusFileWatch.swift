import Foundation
import DeskCore
import PersistenceCore
// Blueprint: | `LivingStatusFileWatch.swift` | Observe durable inputs to the living-status reading |

/// Watch only durable inputs this panel actually reads; unrelated producers can signal refresh without updating displayed state.
public enum LivingStatusFileWatch {
    public enum Availability: Equatable, Sendable {
        case watching(inputCount: Int)
        case unavailable(String)
    }

    public static func watchedPaths(dataRoot: URL) -> [URL] {
        let desk = SwiftNativeDeskStore(dataRoot: dataRoot)
        return [
            // Process-local signals do not cover another process replacing persisted state.
            dataRoot.appendingPathComponent("cognition/organism_state.json"),
            // Watch both the append feed and compaction base because Desk commits may update either.
            desk.opsPath,
            desk.basePath,
            dataRoot.appendingPathComponent("workflows/approvals/requests.json"),
            // Watch the directory because dream reads select the newest dated entry.
            dataRoot.appendingPathComponent("dream_diary", isDirectory: true),
        ]
    }

}

extension LivingStatusFileWatch {
    @concurrent static func observe(
        dataRoot: URL,
        availabilityDidChange: @escaping @Sendable (Availability) async -> Void,
        refresh: @escaping @Sendable () async -> Void
    ) async {
        let paths = watchedPaths(dataRoot: dataRoot)
        let events = FileChangeEvents(paths: paths, emitInitial: false)
        defer { events.cancel() }
        let armed = await events.waitUntilArmed()
        guard !Task.isCancelled else { return }
        let unavailable = Availability.unavailable("status files could not be observed")
        await availabilityDidChange(armed ? .watching(inputCount: paths.count) : unavailable)
        await refresh()
        guard armed, !Task.isCancelled else { return }
        for await _ in events.stream {
            guard !Task.isCancelled else { break }
            await refresh()
        }
        if !Task.isCancelled { await availabilityDidChange(unavailable) }
    }
}
