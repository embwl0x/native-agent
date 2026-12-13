import Foundation
import PersistenceCore
// Blueprint: | `TurnTraceReplayReader.swift` | Record queries for trace summaries |

public struct TurnTraceReplayReader {
    public static func read(_ query: ExperienceStore.DetailQuery, root: URL) async throws -> TraceRead {
        try await TurnTracePersistLane(dataRootOverride: root).events(query)
    }
}
