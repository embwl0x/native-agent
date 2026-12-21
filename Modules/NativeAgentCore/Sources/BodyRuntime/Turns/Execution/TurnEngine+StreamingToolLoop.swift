import Dispatch
import SenseCore
import MacNerves
import MindCore
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import os
import NativeAgentShared
// Blueprint: | `TurnEngine+StreamingToolLoop.swift` | `TurnEngine`: `executeContinuationTurnBody` (the stem's loop: opens the agent's turn part and its `TurnStem` (`TurnEngine+StemOpening.swift`), drives the stem (`TurnEngine+StemEffects.swift`, `TurnEngine+StemModelRound.swift`) and settles the part's run); `practiceRoutes` and `practiceSignal` recognize familiar hand work, completed reads and distinctive openings of successful ability runs; `joinedProse`; `took` is the after-turn line, and each part called records its rounds |

extension TurnEngine {
    func executeContinuationTurnBody(
        surface: String = "chat",
        userMessage: String,
        sessionId: String? = nil,
        toolSessionId: String? = nil,
        runId: String? = nil,
        llm: any LLMClient,
        tools: any ToolDispatchClient,
        context: LazyContextBox,
        progress: ToolProgress? = nil,
        onDelivery: (@Sendable () async -> Void)? = nil,
        cancelFlagPath: URL? = nil,
        providerAdmission: (@Sendable () async throws -> Void)? = nil,
        turn: Turn, work: ChatTurnWork, call: LLMCall
    ) async throws -> TurnEngineResult {
        let partRounds = AbilityRounds()
        return try await holding(turn.with(\.userText, userMessage).with(\.abilityRounds, partRounds)) { turn in
        try await holding(work.with(\.senseReads, work.senseReads ?? SenseTurnReads())) { work in
        if context.opening.userMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && context.opening.imageBlocks.isEmpty {
            throw TurnEngineError.emptyMessage
        }
        let startNs = DispatchTime.now().uptimeNanoseconds
        var dispatchTrace = ContextStageTrace(turn: turn)
        let restarted = turn.resumingCheckpoint.flatMap {
            $0.runId == runId && $0.turnId == turn.id ? $0 : nil
        }
        let stem: TurnStem, inFlight: Bool
        do {
            var part = try await TurnProgram(dataRoot: remPinsDataRoot ?? defaultDataRoot(), surface: surface, stop: cancelFlagPath,
                                          context: context, log: restarted?.log ?? [], turn: turn, deadlines: work.deadlines)
            do {
                inFlight = try await openPart(&part, gathered: context.opening, surface: surface, turn: turn)
                stem = try await openStem(part: part, dispatchTrace: &dispatchTrace, surface: surface, userMessage: userMessage,
                    sessionId: sessionId, toolSessionId: toolSessionId, runId: runId, llm: llm, tools: tools, gathered: context.opening,
                    progress: progress, onDelivery: onDelivery, cancelFlagPath: cancelFlagPath, providerAdmission: providerAdmission,
                    startNs: startNs, restarted: restarted, turn: turn, work: work, call: call, partRounds: partRounds)
            } catch {
                var status = Task.isCancelled || ChatCancelFlag.isRaised(cancelFlagPath) || error is CancellationError ? "stopped" : "error"
                if case TurnEngineError.streamCancelled = error { status = "stopped" }
                settleTurnProgram(part, rounds: partRounds, status: status, turn: turn)
                part.tellAgent()
                throw error
            }
        }
        defer { stem.part.tellAgent() }
        do {
        do {
        defer { turn.observation?.record(stem.tally.counters, dispatches: stem.tally.dispatches, reply: stem.voice.visibleText) }
        if let restarted { try await replayRestart(stem, restarted, inFlight: inFlight) }
        guard let result = try await drive(stem) else {
            throw TurnEngineError.turnPartFailed("Its steps ended the turn without a reply.end.")
        }
        await stem.wire.bookkeeping.value
        let reason = result.resolvedTerminalReason(dataRoot: remPinsDataRoot)
        settleTurnProgram(stem.part, rounds: partRounds,
            status: reason == .replyCompleted || reason.state == .waiting ? "ok" : reason == .cancelled ? "stopped" : "error", turn: turn)
        return result
        } catch {
            await stem.wire.bookkeeping.value
            throw error
        }
        } catch {
            if ChatCancelFlag.interruptedForRestart(cancelFlagPath) {
                await work.checkpoint?.capture(prose: stem.voice.retainedProse,
                    commentaryCharacters: stem.voice.workingCommentaryCharacters, log: stem.part.log, turn: turn)
            }
            var status = Task.isCancelled || ChatCancelFlag.isRaised(cancelFlagPath) || error is CancellationError ? "stopped" : "error"
            if case TurnEngineError.streamCancelled = error { status = "stopped" }
            settleTurnProgram(stem.part, rounds: partRounds, status: status, turn: turn)
            throw error
        }
        }
        }
    }

    func settleTurnProgram(_ part: TurnProgram, rounds partRounds: AbilityRounds, status: String, turn: Turn) {
        do {
            let store = AbilityStore(dataRoot: remPinsDataRoot ?? defaultDataRoot())
            do { try store.recordRun(id: TurnProgram.id, version: part.version,
                receipt: .object(["status": .string(status), "reason": .string(status == "stopped" ? "cancelled" : "")]), turn: turn) }
            catch { nativeLog("The turn program's run was not recorded: %@", error.localizedDescription) }
            for (version, rounds) in try partRounds.take().sorted(by: { ($0.key.id, $0.key.key) < ($1.key.id, $1.key.key) }) {
                do { try store.recordRounds(id: version.id, version: version.key, rounds: rounds, turn: turn) }
                catch { nativeLog("The agent's part %@'s rounds were not recorded: %@", version.id, error.localizedDescription) }
            }
        } catch { nativeLog("This turn's ability rounds were not recorded: %@", error.localizedDescription) }
    }

    enum PracticeKind { case hand, loop, reads, opening }
    typealias PracticeRoute = (signature: String, actions: [String], kind: PracticeKind, looped: Bool)

    private nonisolated static func practiceSequence(_ dispatches: [TurnEngineResult.ToolDispatchRecord]) -> (actions: [String], kind: PracticeKind)? {
        func step(_ receipt: JSONValue, action: String?) -> (name: String, read: Bool)? {
            guard let fields = receipt.objectValue, let action, action != "ability.save",
                  AppActionBinding.declaredBinding(action) != nil, fields["preview"] != .bool(true),
                  let status = fields["status"]?.stringValue, ChatToolOutcome.successStatuses.contains(status),
                  ChatToolOutcome.exactResultClass(receipt) == .succeeded else { return nil }
            if fields["read_only"] == .bool(true) {
                guard fields["execution"] == .string("executed"), (fields["effects"] ?? .string("none")) == .string("none"),
                      ChatToolOutcome.hasReadEvidence(receipt, completeOnly: true, withinPage: true, verdict: .succeeded) else { return nil }
                return (action, true)
            }
            guard fields["execution"] == .string("executed") || fields["execution"] == .string("attempted"),
                  fields["effects"] == nil || fields["effects"] == .string("occurred") else { return nil }
            guard let effect = landedEffect(receipt), effect == "write" || effect == "irreversible" else { return nil }
            return (action, false)
        }
        guard let last = dispatches.last, last.name == "app", let fields = last.result.objectValue else { return nil }
        var actions: [String] = []
        var reads = 0
        let script = last.input["script"] != nil
        let grouped = script || last.input["actions"] != nil
        if grouped {
            guard last.input["preview"] != .bool(true), fields["status"] == .string("ok"),
                  !script || fields["execution"] == .string("executed"), !ScriptObservations.reused(in: last.result),
                  let rows = fields[script ? "calls" : "receipts"]?.arrayValue, rows.count >= 2 else { return nil }
            for row in rows {
                guard let item = step(row, action: row.objectValue?[script ? "call" : "action"]?.stringValue) else { return nil }
                actions.append(item.name)
                if item.read { reads += 1 }
            }
            if let effects = fields["effects"], effects != .string(reads == actions.count ? "none" : "occurred") { return nil }
        } else {
            for record in dispatches.reversed() {
                guard record.name == "app", record.input["preview"] != .bool(true),
                      let item = step(record.result, action: record.input["action"]?.stringValue) else { break }
                actions.append(item.name)
                if item.read { reads += 1 }
            }
            actions.reverse()
        }
        guard reads > 0, actions.count >= 2 else { return nil }
        if grouped && reads == actions.count { return (actions, .reads) }
        guard Set(actions).count >= 2 else { return nil }
        return (actions, .opening)
    }

    nonisolated static func practiceRoutes(_ dispatches: [TurnEngineResult.ToolDispatchRecord],
        repeated: (calls: [JSONValue], call: String, count: Int)) throws -> [PracticeRoute] {
        func identity(_ name: String, _ input: [String: JSONValue]) -> JSONValue {
            var ids = [JSONValue.string(name)]
            if name == "app", case .string(let action)? = input["action"] { ids.append(.string(action)) }
            return .array(ids)
        }
        func steps(_ record: TurnEngineResult.ToolDispatchRecord) -> [JSONValue] {
            if record.name != "app" || record.input["action"]?.stringValue?.isEmpty == false {
                return [identity(record.name, record.input)]
            }
            let fields = record.result.objectValue ?? [:]
            let rows = fields["receipts"]?.arrayValue ?? fields["calls"]?.arrayValue ?? []
            return rows.compactMap { row -> JSONValue? in
                guard let step = row.objectValue,
                      Self.landedEffect(row).map({ ["write", "irreversible"].contains($0) }) == true,
                      let id = step["action"]?.stringValue ?? step["call"]?.stringValue, !id.isEmpty,
                      ToolNameAliases.authoredTool(id) == nil else { return nil }
                return .array([.string("app"), .string(id)])
            }
        }
        let writes = dispatches.filter { record in
            let action = record.name == "app" ? record.input["action"]?.stringValue ?? "" : ""
            guard ToolNameAliases.authoredTool(record.ranCall.tool) == nil,
                  ToolNameAliases.authoredTool(action) == nil else { return false }
            return Self.landedEffect(record.result).map { ["write", "irreversible"].contains($0) } ?? false
        }.flatMap(steps)
        let looped = repeated.count >= 3 && repeated.calls.count == 1
            && !ScriptObservations.reused(in: dispatches.last?.result ?? .null)
        func route(_ steps: [JSONValue], _ kind: PracticeKind) throws -> PracticeRoute {
            let actions = steps.map { $0.arrayValue?.last?.stringValue ?? "" }
            return (try JSONValue.array(steps).serialize(pretty: false), actions, kind, looped)
        }
        var routes: [PracticeRoute] = []
        if let sequence = practiceSequence(dispatches) {
            routes.append(try route(sequence.actions.map { .array([.string("app"), .string($0)]) }, sequence.kind))
        }
        if Set(writes).subtracting([.array([.string("app"), .string("ability.save")])]).count >= 2 {
            routes.append(try route(writes, .hand))
        } else if looped, let call = repeated.calls.first?.objectValue, let name = call["name"]?.stringValue,
                  let input = call["input"]?.objectValue {
            let loop = identity(name, input)
            routes.append(try route([loop], writes.contains(loop) ? .hand : .loop))
        }
        return routes
    }

    private nonisolated static func practiceRecognition(_ practice: PracticeRoute, dataRoot: URL, loop: String) throws -> JSONValue? {
        let actions = practice.actions
        let store = AbilityStore(dataRoot: dataRoot)
        let catalog = try store.catalog()
        var matches: [AbilityStore.File] = []
        var opening: (file: AbilityStore.File, calls: [String])?
        var competing = false
        for file in catalog.files where file.kind == .part && !AbilityStore.isSeed(file) {
            guard catalog.retained[.current]?[file.id] != nil, file.record["status"] == .string("active"),
                  let entry = file.metadata["candidate"]?.objectValue?["program"]?.objectValue?["entry"]?.stringValue,
                  OwnedProgram.Entry(rawValue: entry)?.callable == true,
                  let versions = catalog.states[file.id]?.objectValue?["runs"]?.objectValue?["versions"]?.objectValue,
                  let operations = versions[store.versionKey(file)]?.objectValue?["operations"]?.objectValue else { continue }
            var matched = false
            for operation in operations.values {
                guard let row = operation.objectValue, case .int(let completed)? = row["completed"], completed > 0,
                      let steps = row["scope"]?.objectValue?["calls"]?.arrayValue, steps.count >= actions.count else { continue }
                let calls = steps.map { $0.objectValue?["call"]?.stringValue ?? "" }
                guard calls.starts(with: actions) else {
                    if practice.kind == .hand && calls.contains(actions) { matched = true }
                    continue
                }
                guard !calls.contains(""), steps.allSatisfy({ $0.objectValue?["status"] == .string("ok") }) else { continue }
                if calls == actions {
                    matched = true
                } else if let opening {
                    if opening.file.id != file.id || opening.calls != calls { competing = true }
                } else {
                    opening = (file, calls)
                }
            }
            if matched { matches.append(file) }
            if practice.kind == .hand && matches.count == 3 { break }
        }
        let route = AgentScreen.clip(actions.joined(separator: " → "), 80)
        func name(_ file: AbilityStore.File) -> String {
            let record = file.record
            let words = ["description", "title"].compactMap { record[$0]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            let summary = AgentScreen.clip(AppActions.firstSentence(ContextSecretContentPolicy.redactedFragment(words)), 128)
            return summary.isEmpty ? file.id : "\(file.id) “\(summary)”"
        }
        if practice.kind == .hand && !matches.isEmpty {
            return .string("You’ve used \(route) in completed runs of " + matches.map(name).joined(separator: " · ")
                + ". Reuse a part if its outcome fits, or make a sibling if it differs." + loop)
        }
        let file: AbilityStore.File, relation: String
        if matches.count == 1, practice.kind == .reads || opening == nil {
            file = matches[0]
            relation = "matches the calls in a completed run of"
        } else if matches.isEmpty, let opening, !competing, Set(actions).count >= 2 {
            file = opening.file
            relation = "is how a completed run began for"
        } else { return nil }
        let call = AgentScreen.clip(Parts.runWords(file.id, file.record), 160)
        let advice = opening?.file.id == file.id && matches.isEmpty ? "If it fits what remains, \(call). Avoid repeating effects." : "Next time, \(call)."
        return .string("\(route) \(relation) \(name(file)). " + advice + loop)
    }

    nonisolated static func practiceSignal(_ dispatches: [TurnEngineResult.ToolDispatchRecord],
        repeated: (calls: [JSONValue], call: String, count: Int), checked: inout Set<String>, dataRoot: URL, turn: Turn) -> JSONValue? {
        do {
            let routes = try practiceRoutes(dispatches, repeated: repeated).filter { checked.insert($0.signature).inserted }
            guard !routes.isEmpty else { return nil }
            let first = try FamiliarLines.firstMet(routes.map { "practice: " + $0.signature }, dataRoot: dataRoot)
            for practice in routes {
                let fresh = first.contains("practice: " + practice.signature)
                var recognition: JSONValue?
                if !fresh && practice.kind != .loop {
                    do {
                        let loop = practice.looped ? " You called \(AgentScreen.clip(repeated.call, 64)) \(repeated.count) rounds in a row." : ""
                        recognition = try practiceRecognition(practice, dataRoot: dataRoot, loop: loop)
                    } catch {
                        nativeLog("Practice could not read completed operations: %@", error.localizedDescription)
                    }
                }
                let noted = !fresh && (recognition != nil || practice.kind == .hand || practice.kind == .loop)
                TurnTraceBus.fireFromContext(kind: "practice.keep", payload: .object([
                    "practice": .string(practice.signature), "met": .string(fresh ? "first" : "again"), "noted": .bool(noted),
                ]), turn: turn)
                guard noted else { continue }
                var signal: [String: JSONValue] = ["route": .string(practice.signature), "hand": .bool(practice.kind != .loop)]
                signal["recognition"] = recognition
                if practice.looped { signal["loop"] = .object(["call": .string(repeated.call), "count": .int(Int64(repeated.count))]) }
                return .object(signal)
            }
            return nil
        } catch {
            TurnTraceBus.fireFromContext(kind: "practice.keep", payload: .object(["failed": .string(error.localizedDescription)]), turn: turn)
            return nil
        }
    }

    nonisolated static func took(rounds: Int, tokens: Int?, seconds: Int, repeated: (call: String, count: Int)) -> String {
        let amount: String
        if let tokens {
            amount = tokens >= 1_000_000 ? String(format: "%.1fM", Double(tokens) / 1_000_000)
                : tokens >= 1_000 ? "\(tokens / 1_000)k" : "\(tokens)"
        } else { amount = "unavailable" }
        var line = "This took \(rounds) round\(rounds == 1 ? "" : "s")" + (tokens == nil ? ", token usage unavailable" : ", \(amount) tokens")
            + (seconds < 90 ? ", \(seconds) seconds" : ", \(Int((Double(seconds) / 60).rounded())) minutes")
        if repeated.count > 1 { line += "; \(repeated.count) rounds in a row called \(repeated.call)" }
        return line + "."
    }

    nonisolated static func joinedProse(_ head: String, _ tail: String) -> String {
        let head = String(head[..<(head.lastIndex { !$0.isWhitespace }.map(head.index(after:)) ?? head.startIndex)])
        let tail = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        return head.isEmpty || tail.isEmpty ? head + tail : head + "\n\n" + tail
    }
}
