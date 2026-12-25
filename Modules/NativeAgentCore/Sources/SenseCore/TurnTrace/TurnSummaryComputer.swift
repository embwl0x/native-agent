import Foundation
import NativeAgentShared
// Blueprint: | `TurnSummaryComputer.swift` | Content-free phone summary metrics, projection and transport budgets |

public enum TurnSummaryComputer {

    public static let maxTurns = 200

    public static let maxBytes = 256 * 1024

    enum Kind: String, Sendable {
        case assemblyStage = "assembly.stage", streamTick = "stream.tick", llmCall = "llm.call", toolDispatch = "tool.dispatch",
             fileTouch = "file.touch", memoryCommit = "memory.commit", other

        init(_ kind: String) { self = Self(rawValue: kind) ?? .other }
    }

    public static let maxIdentityFieldLength = 120

    static func compute(from turns: [TurnMarks]) throws -> Data {
        let encoder = makeEncoder()
        let totalTurnsSeen = turns.count

        func capped(_ s: String?) -> String? {
            guard let s else { return nil }
            return s.count > maxIdentityFieldLength ? String(s.prefix(maxIdentityFieldLength)) : s
        }

        let all: [TurnSummaryRecord] = turns.prefix(maxTurns).map { turn in
            let (tokens, ttft) = llmSummary(turn.marks)
            var kinds: [String: Int] = [:]
            for mark in turn.marks { kinds[mark.kind.rawValue, default: 0] += 1 }
            return TurnSummaryRecord(
                id: capped(turn.id) ?? turn.id,
                surface: capped(turn.surface),
                sessionId: capped(turn.sessionId),
                startedAt: turn.startedAt,
                lastAt: turn.lastAt,
                eventCount: turn.marks.count,
                wallMs: max(0, Int(turn.lastAt.timeIntervalSince(turn.startedAt) * 1000)),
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

        return try EncodedPrefix.largestPrefix(count: all.count, maximumEncodedBytes: maxBytes) { count in
            try encoder.encode(file(count, truncated: totalTurnsSeen > count))
        }.data
    }

    private static func llmSummary(_ marks: [TurnMarks.Mark]) -> (tokens: Int?, ttftMs: Int?) {
        var total: Int64?
        var first: Int64?
        for mark in marks {
            guard case .call(let tokens, let ttft) = mark.measure else { continue }
            switch tokens {
            case .absent: break
            case .damaged: return (nil, nil)
            case .of(let count):
                let sum = (total ?? 0).addingReportingOverflow(count)
                guard !sum.overflow else { return (nil, nil) }
                total = sum.partialValue
            }
            guard first == nil else { continue }
            switch ttft {
            case .absent: break
            case .damaged: return (nil, nil)
            case .of(let count): first = count
            }
        }
        return (total.flatMap(Int.init(exactly:)), first.flatMap(Int.init(exactly:)))
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return encoder
    }
}
