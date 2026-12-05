import Foundation
import NativeAgentShared
// Blueprint: | `TurnSummaryComputer.swift` | Content-free phone summary projection and transport budgets |

public enum TurnSummaryComputer {

    /// About 200 summaries at 250 bytes each fit comfortably below the snapshot byte cap.
    public static let maxTurns = 200

    /// Stay well below the phone's 4 MB read limit; drop oldest turns until the encoded payload fits.
    public static let maxBytes = 256 * 1024

    /// Allowlist kind keys so freeform emitter content cannot enter phone snapshots; bucket unknown kinds as other.
    public static let allowedKinds: Set<String> = [
        "assembly.stage", "stream.tick", "llm.call",
        "tool.dispatch", "file.touch", "thinking.delta", "memory.commit",
    ]
    public static let otherKindBucket = "other"

    public static let maxIdentityFieldLength = 120

    public static func compute(from groups: [TurnTraceGroup]) throws -> Data {
        let encoder = makeEncoder()
        let totalTurnsSeen = groups.count

        func capped(_ s: String?) -> String? {
            guard let s else { return nil }
            return s.count > maxIdentityFieldLength ? String(s.prefix(maxIdentityFieldLength)) : s
        }

        let all: [TurnSummaryRecord] = groups.prefix(maxTurns).map { group in
            var kinds: [String: Int] = [:]
            for event in group.events {
                let key = allowedKinds.contains(event.kind) ? event.kind : otherKindBucket
                kinds[key, default: 0] += 1
            }
            return TurnSummaryRecord(
                id: capped(group.id) ?? group.id,
                surface: capped(group.surface),
                sessionId: capped(group.sessionId),
                startedAt: group.startedAt,
                lastAt: group.lastAt,
                eventCount: group.eventCount,
                wallMs: group.wallMs,
                llmTokens: group.llmTokens,
                ttftMs: group.ttftMs,
                kinds: kinds
            )
        }

        func file(_ count: Int, truncated: Bool) -> TurnSummaryFile {
            TurnSummaryFile(
                summaries: Array(all.prefix(count)),
                truncated: truncated,
                totalTurnsSeen: totalTurnsSeen
            )
        }

        var current = file(all.count, truncated: totalTurnsSeen > maxTurns)
        let bounded = try? EncodedPrefix.largestPrefix(count: all.count, maximumEncodedBytes: maxBytes) { count in
            current = file(count, truncated: totalTurnsSeen > count)
            return try encoder.encode(current)
        }
        guard let bounded else { return try encoder.encode(current) }
        return bounded.data
    }

    /// Measure the same sorted-key, ISO8601 encoding the snapshot writes.
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return encoder
    }
}
