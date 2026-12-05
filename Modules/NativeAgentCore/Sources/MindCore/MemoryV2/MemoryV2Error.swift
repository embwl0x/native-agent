import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryV2Error.swift` | Memory operation and candidate errors and typed refusal |

public enum MemoryV2Error: Error, LocalizedError {
    case invalidQuery
    case recordNotFound
    case storageUnavailable
    case underlying(String)

    static func rejectedCandidate(_ reason: String, effects: ToolFailureError.Effects = .none) -> ToolFailureError {
        ToolFailureError("Not durable memory: \(reason)", effects: effects,
            code: "memory_candidate_rejected", status: .refused,
            instruction: "Keep only a durable fact, preference, decision or experience; do not resubmit this rejected candidate.", recovery: .terminal)
    }

    static func forgottenContent(_ reason: String, effects: ToolFailureError.Effects = .none) -> ToolFailureError {
        ToolFailureError(reason, effects: effects, code: "memory_tombstoned", status: .refused,
            instruction: "Leave forgotten content forgotten; do not resubmit it or a paraphrase.", recovery: .terminal)
    }

    static func staleSupersession(_ reason: String) -> ToolFailureError {
        ToolFailureError(reason, effects: .none,
            nextCall: ToolFailureError.call("app", ["action": .string("memory.list")]),
            code: "memory_supersession_stale", status: .refused,
            instruction: "Read current memories and stage a newly reviewed replacement; do not resubmit the stale proposal.", recovery: .inspect)
    }

    public var failure: ToolFailureError {
        switch self {
        case .invalidQuery:
            return ToolFailureError("Memory text or query is empty.", argumentPath: "text / query", accepted: "nonempty text",
                effects: .none, nextCall: ToolFailureError.call("app", ["find": .string("memory")]), code: "memory_text_empty", status: .refused,
                instruction: "Supply nonempty text in the original call.", recovery: .correctArguments)
        case .recordNotFound:
            return ToolFailureError("The requested memory record or proposal is unavailable.", effects: .none,
                nextCall: ToolFailureError.call("app", ["page": .string("memories")]),
                code: "memory_record_unavailable", instruction: "Read current memories and pending proposals before choosing an id.", recovery: .inspect)
        case .storageUnavailable:
            return Self.storeFailure("The memory store is unavailable.", code: "memory_store_unavailable")
        case .underlying(let m):
            return ToolFailureError(m, effects: .unknown,
                nextCall: ToolFailureError.call("app", ["page": .string("memories")]),
                code: "memory_operation_failed", instruction: "Inspect the reported cause before repeating this memory operation.", recovery: .inspect)
        }
    }

    static func storeFailure(_ detail: String, code: String) -> ToolFailureError {
        ToolFailureError(detail, effects: .unknown, owner: "memory store",
            nextCall: ToolFailureError.call("app", ["page": .string("memories")]), code: code,
            instruction: "Read memory diagnostics; repair the reported cause without deleting saved memories.")
    }

    static func describe(_ failure: ToolFailureError) -> String {
        [failure.code, failure.message, failure.instruction,
         failure.nextCall.map { "Call: \($0)" } ?? failure.tap.map { "Control: \($0)" }
            ?? failure.argumentPath.map { "Argument: \($0)" }]
            .compactMap { $0 }.joined(separator: " ")
    }

    public var errorDescription: String? { Self.describe(failure) }
}
