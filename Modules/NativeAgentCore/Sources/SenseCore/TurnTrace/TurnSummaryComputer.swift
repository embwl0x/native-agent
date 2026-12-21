import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnSummaryComputer.swift` | Content-free phone summary metrics, projection and transport budgets |

public enum TurnSummaryComputer {

    public static let maxTurns = 200

    public static let maxBytes = 256 * 1024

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
            let (tokens, ttft) = llmSummary(group.events)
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
                llmTokens: tokens,
                ttftMs: ttft,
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

    private static func llmSummary(_ events: [TurnTraceEvent]) -> (tokens: Int?, ttftMs: Int?) {
        var tokenTotal: Int64?
        var ttft: Int?
        do {
            for event in events where event.kind == "llm.call" {
                guard let payload = event.payload.objectValue else { continue }
                for key in ["inputTokens", "outputTokens"] {
                    if let count = try TraceMeasurement.value(payload[key], field: key) {
                        tokenTotal = try TraceMeasurement.add(tokenTotal ?? 0, count, field: key)
                    }
                }
                if ttft == nil, let count = try TraceMeasurement.value(payload["ttftMs"], field: "ttftMs") {
                    ttft = Int(exactly: count)
                }
            }
        } catch {
            return (nil, nil)
        }
        return (tokenTotal.flatMap(Int.init(exactly:)), ttft)
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return encoder
    }
}
