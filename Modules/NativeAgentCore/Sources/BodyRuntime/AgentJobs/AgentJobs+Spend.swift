import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AgentJobs+Spend.swift` | Recorded calls by own attempt and distinct shared commissioning turns, with the inspector's logical inputs and only attempt-specific peer counters, for trusted reads |

extension AgentJobs {
    static func peerSpend(_ job: AgentJob) -> JobEntry.Spent {
        guard let usage = job.attempt?.usage, usage.input != nil || usage.output != nil || usage.read != nil || usage.created != nil
        else { return .init(unknown: true) }
        return .init(inputTokens: usage.input, outputTokens: usage.output, cachedInputTokens: usage.read, cacheCreationInputTokens: usage.created)
    }

    private struct Window: Sendable {
        let start: Date
        let end: Date?
        var turn: String?
        var spent = JobEntry.Spent()

        mutating func note(_ event: TurnTraceEvent) {
            if turn == nil, event.kind == "turn.accepted", !event.turnId.isEmpty, event.turnId != "unknown" { turn = event.turnId }
            if event.kind == "llm.call" { spent.count(event) }
        }

        func result() -> JobEntry.Spent {
            var result = spent
            if let end { result.elapsedSeconds = Int(exactly: max(0, end.timeIntervalSince(start)).rounded(.down)) }
            if let turn {
                result.readWith = ActionCall(action: "trace.usage", args: ["by": .string("turn"), "turn_id": .string(turn),
                    "since": .string(NativeTimestampFormat.fractionalZulu(start))])
            }
            return result
        }
    }

    static func spent(_ job: AgentJob, reading turn: Turn, into entry: inout JobEntry, dataRoot: URL,
                      excluding counted: Set<String> = [], now: Date = Date()) async {
        defer { if turn.untrustedSteering { entry.withholdSpend() } }
        guard !turn.untrustedSteering else { return }
        let reader = TurnTraceRecentReader(dataRootOverride: dataRoot)
        if job.isOwn {
            let previous = job.earlier ?? []
            var windows = previous.map { Window(start: $0.startedAt, end: $0.endedAt, turn: $0.turn) }
            windows.append(Window(start: job.startedAt, end: job.state.isTerminal ? job.endedAt : now, turn: nil))
            do {
                let scan = try await reader.scan(now: now, since: windows.map(\.start).min(), kinds: ["turn.accepted", "llm.call"],
                                                sessionID: job.id, into: windows) { rows, event in
                    if let i = rows.lastIndex(where: { row in row.start <= event.ts && row.end.map { event.ts <= $0 } == true }) {
                        rows[i].note(event)
                    }
                    return true
                }
                windows = scan.found
                if scan.unreadable > 0 {
                    for i in windows.indices { windows[i].spent.callsUnavailable = "Some recorded calls could not be read." }
                }
            } catch {
                for i in windows.indices { windows[i].spent.callsUnavailable = error.localizedDescription }
            }
            let current = windows.removeLast()
            entry.turn = current.turn
            entry.spent = current.result()
            for i in windows.indices where entry.previous?.indices.contains(i) == true {
                entry.previous?[i].turn = windows[i].turn
                entry.previous?[i].commissionedBy = previous[i].commissionedBy
                entry.previous?[i].spent = windows[i].result()
            }
        } else {
            entry.spent = peerSpend(job)
        }
        var parents = Set(entry.previous?.compactMap(\.commissionedBy) ?? [])
        if let parent = job.commission.turn { parents.insert(parent) }
        parents.subtract(counted)
        parents.remove("")
        parents.remove("unknown")
        guard !parents.isEmpty, !turn.untrustedSteering else { return }
        do {
            let scan = try await reader.scan(now: now, since: nil, turns: Array(parents), kinds: ["llm.call"],
                                              sessionID: nil, into: [String: JobEntry.Spent]()) { shared, event in
                shared[event.turnId, default: .init()].count(event)
                return true
            }
            if !scan.found.isEmpty { entry.shared = scan.found }
            if scan.unreadable > 0 { entry.sharedGap = "Some shared calls could not be read." }
        } catch { entry.sharedGap = error.localizedDescription }
    }
}

extension JobsAwaited {
    mutating func withholdSpend() {
        func withheld(_ entry: JobEntry) -> JobEntry {
            var row = entry
            row.withholdSpend()
            return row
        }
        ended = ended.map(withheld)
        waiting = waiting?.map(withheld)
        working = working?.map(withheld)
        unavailable = unavailable?.map(withheld)
    }
}

extension JobEntry {
    mutating func withholdSpend() {
        turn = nil
        spent = nil
        shared = nil
        sharedGap = nil
        previous = previous?.map { row in
            var row = row
            row.turn = nil
            row.commissionedBy = nil
            row.spent = nil
            return row
        }
    }
}

extension JobEntry.Spent {
    mutating func count(_ event: TurnTraceEvent) {
        let fields = event.payload.objectValue ?? [:]
        func count(_ key: String) -> Int? {
            guard case .int(let value)? = fields[key], value >= 0 else { return nil }
            return Int(exactly: value)
        }
        let read = count("cacheReadInputTokens"), created = count("cacheCreationInputTokens")
        let additive = fields["additiveInputCounters"]?.boolValue
            ?? fields["provider"]?.nonemptyString.map { LLMUsageAccounting.additiveInputCounters(for: $0) }
        let input = additive.flatMap {
            LLMUsageAccounting.logicalInputTokens(input: count("inputTokens"), cacheRead: read, cacheCreation: created, additive: $0)
        }
        let first = modelCalls == nil
        func adding(_ total: Int?, _ value: Int?) -> Int? {
            guard let value else { return nil }
            if first { return value }
            guard let total else { return nil }
            let sum = total.addingReportingOverflow(value)
            return sum.overflow ? nil : sum.partialValue
        }
        modelCalls = (modelCalls ?? 0) + 1
        inputTokens = adding(inputTokens, input)
        outputTokens = adding(outputTokens, count("outputTokens"))
        cachedInputTokens = adding(cachedInputTokens, read)
        cacheCreationInputTokens = adding(cacheCreationInputTokens, created)
    }
}
