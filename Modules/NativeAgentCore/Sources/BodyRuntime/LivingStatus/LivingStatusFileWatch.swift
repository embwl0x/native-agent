import Foundation
import DeskCore
import PersistenceCore
// Blueprint: | `LivingStatusFileWatch.swift` | Observe organism state, dream memory and the policy governing its reading |

public enum LivingStatusFileWatch {
    public enum Availability: Equatable, Sendable {
        case watching(inputCount: Int)
        case unavailable(String)
    }

    public static func watchedPaths(dataRoot: URL) -> [URL] {
        [
            dataRoot.appendingPathComponent("cognition/organism_state.json"),
            TrustCenter.policyURL(dataRoot: dataRoot),
            dataRoot.appendingPathComponent("memory/memory.sqlite"),
            dataRoot.appendingPathComponent("memory/memory.sqlite-wal"),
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
