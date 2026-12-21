import Foundation
import DeskCore
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MindStream+Settlement.swift` | Thought claims and checked completion from live, steered and recovered turns. Only source words from an unsteered thought's successful reads reach open questions. |

extension MindStream {
    struct ThoughtRun: NativeAgentCore.TurnPart, Codable, Sendable {
        static let unset: ThoughtRun? = nil
        let turnID: String
        let startedAt: Date
        let process: String
        let thought: Thought
        let opening: JSONValue
        let earlierSources: [String]
        let hour: HourOpportunity?
        let repairIDs: [String]
        var mindEpoch: UInt64? = nil
        let queueSubject: String?

        var steering: [String] {
            let gap = opening.objectValue?["earlierDrive"]?.objectValue?["fromBeforeRecord"] == .bool(true)
            return gap && !earlierSources.contains("unrecorded") ? earlierSources + ["unrecorded"] : earlierSources
        }
    }

    struct ThoughtEnding: Sendable {
        let state: TurnTraceEvent.TerminalState
        let reply: ChatResponse?

        init(state: TurnTraceEvent.TerminalState, reply: ChatResponse? = nil) {
            self.state = state
            self.reply = reply
        }
    }

    static func thoughtID(_ run: String) -> String { "thought:" + run }

    static func boundThoughtID(_ turn: Turn) -> String? {
        guard turn.session == Attention.stream, let thought = turn[ThoughtRun.self],
              thought.turnID == turn.id, thought.thought.run == turn.run else { return nil }
        return thoughtID(turn.run)
    }

    static func thoughtRun(_ batch: Attention.Batch) throws -> ThoughtRun {
        guard let context = batch.context else { throw ExperienceStore.LawError.unknown(batch.deliveryID) }
        let run = try JSONDecoder().decode(ThoughtRun.self, from: context)
        guard let id = run.thought.run, thoughtID(id) == batch.deliveryID, run.thought.session == batch.route,
              batch.route == Attention.stream, !run.turnID.isEmpty,
              let opening = run.opening.objectValue?["happenings"]?.arrayValue,
              opening.map({ $0.objectValue?["id"]?.stringValue }) == batch.members.map(Optional.some) else {
            throw ExperienceStore.LawError.reused(batch.deliveryID)
        }
        return run
    }

    static func admitThought(_ turn: Turn) async throws {
        guard let id = boundThoughtID(turn) else { return }
        try Task.checkCancellation()
        let state = try await requiredBatch(id, on: Attention.stream, dataRoot: turn.dataRoot)
        let checkpoint = try requireThoughtOpening(state.batch, turnID: turn.id, runID: turn.run, dataRoot: turn.dataRoot)
        guard try thoughtRun(state.batch).turnID == turn.id,
              let words = turn.userText, checkpoint.userMessage == words, SHA256Hex.of(utf8: words) == state.batch.digest,
              state.end == nil, state.reader == nil || state.reader == turn.id else {
            throw ExperienceStore.LawError.otherAttempt(state.batch.deliveryID, turn.id)
        }
        let members = try await Attention.members(of: state.batch, dataRoot: turn.dataRoot)
        if let causal = members.first(where: { MyQueue.isCausalMoment($0.happening) }) {
            if state.reader == nil {
                guard let prepared = turn[CausalThoughtAdmission.self], prepared.happening.id == causal.id,
                      try await causalStep(causal, turn: turn, spending: state.batch, matching: prepared.step) != nil else {
                    throw CancellationError()
                }
            }
        } else {
            guard try await Attention.claim(state.batch, reader: turn.id, dataRoot: turn.dataRoot) else {
                throw ExperienceStore.LawError.otherAttempt(id, turn.id)
            }
            await HeldSends.delivered(HeldSends.answers(inNews: members), via: "news", dataRoot: turn.dataRoot)
        }
    }

    static func claimSteeredThoughts(in checkpoint: TurnCheckpoint, reader: Turn) async throws -> Set<String> {
        var runs: Set<String> = []
        for arrival in try checkpoint.attentionArrivals() {
            let state = try await requiredBatch(arrival.id, on: checkpoint.sessionId, dataRoot: reader.dataRoot)
            let run = try thoughtRun(state.batch)
            guard run.turnID == arrival.turnID, run.thought.run == arrival.runID, SHA256Hex.of(utf8: arrival.words) == state.batch.digest else {
                throw ExperienceStore.LawError.reused(arrival.id)
            }
            if state.end?.status != .completed || state.reader != reader.id {
                try Task.checkCancellation()
                _ = try requireThoughtOpening(state.batch, turnID: arrival.turnID, runID: arrival.runID, dataRoot: reader.dataRoot)
                guard try await Attention.claim(state.batch, reader: reader.id, dataRoot: reader.dataRoot) else {
                    throw ExperienceStore.LawError.otherAttempt(arrival.id, reader.id)
                }
            }
            runs.insert(arrival.runID)
        }
        return runs
    }

    static func restoreThought(_ checkpoint: TurnCheckpoint, turn: Turn) async throws -> Turn {
        guard let id = checkpoint.attentionBatchID else { return turn }
        let state = try await requiredBatch(id, on: checkpoint.sessionId, dataRoot: turn.dataRoot)
        let run = try thoughtRun(state.batch)
        guard state.end == nil, run.turnID == turn.id, run.thought.run == turn.run, state.reader == nil || state.reader == turn.id else {
            throw ExperienceStore.LawError.otherAttempt(id, turn.id)
        }
        var turn = turn
        turn[ThoughtRun.self] = run
        turn.attended = run.opening
        return turn
    }

    private static func requiredBatch(_ id: String, on session: String, dataRoot: URL) async throws -> Attention.BatchState {
        guard let state = try await Attention.batch(id, on: session, dataRoot: dataRoot) else {
            throw ExperienceStore.LawError.unknown(id)
        }
        return state
    }

    private static func requireThoughtOpening(_ batch: Attention.Batch, turnID: String, runID: String, dataRoot: URL) throws -> TurnCheckpoint {
        guard let opening = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: batch.route, turnId: turnID),
              opening.runId == runID, opening.attentionBatchID == batch.deliveryID,
              SHA256Hex.of(utf8: opening.userMessage) == batch.digest else {
            throw PersistenceCoreError.ioFailure("The thought has no checked opening checkpoint.")
        }
        return opening
    }

    static func finishConfirmedArrivals(_ ids: Set<String>, session: String, reader: Turn) async throws {
        for id in ids.sorted() {
            let state = try await requiredBatch(id, on: session, dataRoot: reader.dataRoot)
            try await finishSteeredThought(state, reader: reader)
        }
    }

    private static func finishSteeredThought(_ state: Attention.BatchState, reader: Turn) async throws {
        let run = try thoughtRun(state.batch)
        guard state.reader == reader.id, run.turnID != reader.id else {
            throw ExperienceStore.LawError.otherAttempt(state.batch.deliveryID, reader.id)
        }
        let evidence = Experience.Ref(source: "thought", id: thoughtID(reader.run))
        if state.end == nil {
            try await finishThought(state, run: run, accepting: true, by: evidence, terminal: nil, dataRoot: reader.dataRoot)
        } else if state.end?.status != .completed || state.end?.evidence != evidence {
            throw ExperienceStore.LawError.secondOutcome(state.batch.deliveryID)
        }
        let members = try await Attention.members(of: state.batch, dataRoot: reader.dataRoot)
        await HeldSends.delivered(HeldSends.answers(inNews: members), via: "news", dataRoot: reader.dataRoot)
        if let arrival = try TurnCheckpoint.read(dataRoot: reader.dataRoot, sessionId: state.batch.route, turnId: run.turnID) {
            guard arrival.runId == run.thought.run, arrival.canRetire() else { throw ExperienceStore.LawError.reused(state.batch.deliveryID) }
            try arrival.remove(dataRoot: reader.dataRoot)
        }
    }

    static func finishThoughts(readBy turn: Turn, checkpoint: TurnCheckpoint?, ending: ThoughtEnding,
                               cognition: NativeCognitionRuntime?) async throws {
        guard turn.session == Attention.stream else { return }
        let root = turn.dataRoot
        _ = try checkpoint?.attentionBatchIDs()
        var failures: [String] = []
        for arrival in try checkpoint?.attentionArrivals() ?? [] {
            do {
                let state = try await requiredBatch(arrival.id, on: Attention.stream, dataRoot: root)
                let run = try thoughtRun(state.batch)
                guard run.turnID == arrival.turnID, run.thought.run == arrival.runID,
                      SHA256Hex.of(utf8: arrival.words) == state.batch.digest else { throw ExperienceStore.LawError.reused(arrival.id) }
                if checkpoint?.attentionDeliveries?.contains(arrival.id) == true {
                    try await finishSteeredThought(state, reader: turn)
                } else if state.end == nil, state.reader == turn.id {
                    _ = try requireThoughtOpening(state.batch, turnID: arrival.turnID, runID: arrival.runID, dataRoot: root)
                    try await Attention.release(state.batch, reader: turn.id, dataRoot: root)
                }
            } catch {
                failures.append(arrival.id + ": " + error.localizedDescription)
            }
        }
        let own = checkpoint?.attentionBatchID ?? boundThoughtID(turn)
        if let own {
            do {
                let state = try await requiredBatch(own, on: Attention.stream, dataRoot: root)
                if state.end == nil { try await finishOwnThought(state, reader: turn, ending: ending, cognition: cognition) }
            } catch {
                failures.append(own + ": " + error.localizedDescription)
            }
        }
        if !failures.isEmpty { throw PersistenceCoreError.ioFailure(failures.joined(separator: "\n")) }
    }

    private static func finishOwnThought(_ state: Attention.BatchState, reader turn: Turn, ending: ThoughtEnding,
                                         cognition: NativeCognitionRuntime?) async throws {
        let root = turn.dataRoot
        let run = try thoughtRun(state.batch)
        guard run.turnID == turn.id, run.thought.run == turn.run, state.reader == nil || state.reader == turn.id else {
            throw ExperienceStore.LawError.otherAttempt(state.batch.deliveryID, turn.id)
        }
        let id = state.batch.deliveryID
        let evidence = Experience.Ref(source: "thought", id: id)
        let response = ending.reply
        let status = ending.state
        let steeredBy = turn.steeringStamp(sources: run.steering)
        let wonderingSaved = try await keepWondering(run, response: response, cognition: cognition,
            steeredBy: steeredBy, evidence: evidence, dataRoot: root)
        let silent = run.opening.objectValue?["noop"]?.objectValue?["silent"] == .bool(true)
        let observed: Thought.Outcome
        if state.reader != nil, status == .completed || status == .failed || status == .stopped {
            observed = try await Attention.outcome(turnID: turn.id, startedAt: run.startedAt, dataRoot: root,
                wonderingSaved: wonderingSaved, withheld: silent && response?.isSilentCompletion == true)
        } else { observed = .failed }
        let accepting = status == .completed || status == .waiting || observed == .hit
        if accepting, state.reader != turn.id {
            throw ExperienceStore.LawError.otherAttempt(state.batch.deliveryID, turn.id)
        }
        let outcome: Thought.Outcome = status == .completed ? observed : .failed
        let terminal = Experience(id: id, kind: .thought, cause: run.thought.happenings,
            evidence: [.init(source: "turn", id: turn.run)], outcome: .init(thought: outcome),
            addressedTo: ["conversation:" + Attention.stream], thought: run.thought, steeredBy: steeredBy)
        try await finishThought(state, run: run, accepting: accepting, by: evidence, terminal: terminal, dataRoot: root)
        if status == .completed, steeredBy.isEmpty, let cognition {
            let read = readBack(turn.observation?.toolDispatches ?? [], turn: turn)
            if !read.isEmpty, let epoch = run.mindEpoch {
                _ = try? await cognition.substrate.touchOpenQuestions(read: read, source: id, epoch: epoch,
                    sparing: turn.careWakes.map(\.careID),
                    movedBy: turn.afterTurnOrigin.map { "exchange:\(Attention.stream)/\($0.messageId)" })
            }
            await cognition.caresSourceChanged()
        }
        if outcome.settlesReadRepair {
            await RepairOwed.settle(root, owner: Attention.stream, after: "thought.read", evidence: evidence).value
        }
    }

    private static func readBack(_ dispatches: [TurnEngineResult.ToolDispatchRecord], turn: Turn) -> String {
        dispatches.flatMap { dispatch -> [String] in
            let tool = ToolNameAliases.canonical(dispatch.name)
            guard dispatch.allowsReadBack, !ChatToolDispatchTracer.isPreview(tool: tool, input: dispatch.input),
                  (dispatch.input["script"] ?? .null) == .null else { return [] }
            guard tool == "app", case .array(let calls)? = dispatch.input["actions"] else {
                return readStep(dispatch.input, tool: tool, receipt: dispatch.result, turn: turn)
            }
            return (ToolResult.stepAnswer(dispatch.result).objectValue?["receipts"]?.arrayValue ?? []).flatMap { receipt -> [String] in
                guard case .int(let raw)? = receipt.objectValue?["step"], let step = Int(exactly: raw), step > 0, step <= calls.count,
                      case .object(let call) = calls[step - 1] else { return [] }
                return readStep(call, tool: "app", receipt: receipt, turn: turn)
            }
        }.joined(separator: "\n")
    }

    private static func readStep(_ input: [String: JSONValue], tool: String, receipt: JSONValue, turn: Turn) -> [String] {
        let reply = ToolResult(receipt)
        guard reply.outcome == .succeeded, reply.hasReadEvidence(),
              input["preview"] != .bool(true), receipt.objectValue?["execution"] != .string("preview"),
              (input["actions"] ?? .null) == .null, (input["script"] ?? .null) == .null else { return [] }
        let answer = ToolResult.stepAnswer(receipt)
        guard answer.objectValue?["redacted"] != .bool(true) else { return [] }
        if tool == "app", (input["action"] ?? .null) == .null {
            guard input["item"]?.nonblankString != nil, let page = answer.objectValue,
                  page["page_read"] == .bool(true), page["page"] == .string("chat"),
                  let conversation = page["conversation"]?.objectValue else { return [] }
            return conversationWords(conversation)
        }
        guard let binding = try? AppActionBinding.action(tool: tool, input: input, turn: turn), binding.read else { return [] }
        let fields = answer.objectValue ?? [:]
        func rows(_ key: String) -> [[String: JSONValue]] { JSONValue.objectArray(fields[key]) }
        func words(_ row: [String: JSONValue], _ keys: String...) -> [String] { keys.compactMap { row[$0]?.stringValue } }
        switch binding.tool {
        case "read_chat_message": return historyWords(fields)
        case "search_chat_history":
            return rows("hits").flatMap { hit -> [String] in
                guard hit["session_id"] != .string(Attention.stream) else { return [] }
                let own = JSONValue.objectArray(hit["own_messages"]).compactMap { $0["agent"] == nil ? $0["preview"]?.stringValue : nil }
                let nearby = JSONValue.objectArray(hit["surrounding_messages"])
                return own + historyWords(hit) + nearby.flatMap(historyWords)
            }
        case "chat_conversations": return conversationWords(fields)
        case "agent_read":
            return words(fields, "reply") + rows("exchanges").compactMap { row in
                row["text_kind"] == .string("reply") ? row["text"]?.stringValue : nil
            }
        case "web_search":
            let snippets = rows("results").flatMap { words($0, "title", "snippet") }
            return JSONValue.stringArray(fields["answers"]) + snippets + rows("infoboxes").flatMap { words($0, "title", "summary") }
        case "read_page", "browser.read_text": return words(fields, "title", "text", "content", "markdown")
        case "read_file", "file_excerpt":
            if case .string(let text) = answer { return [text] }
            return ([fields] + rows("files").compactMap { $0["result"]?.objectValue }).flatMap { file -> [String] in
                guard file["redacted"] != .bool(true) else { return [] }
                if let text = (file["content"] ?? file["excerpt"])?.stringValue { return [text] }
                return JSONValue.objectArray(file["records"]).compactMap { $0["text"]?.stringValue }
            }
        case "mac_calendar_list_upcoming": return rows("events").compactMap { $0["title"]?.stringValue }
        case "mac_reminders_query", "mac_reminders_read", "mac_reminders_list_due_today":
            let parts = ["today", "overdue"].flatMap { JSONValue.objectArray(fields[$0]?.objectValue?["reminders"]) }
            let reminders = rows("reminders") + parts + [JSONValue.objectOrEmpty(fields["reminder"])]
            return reminders.flatMap { words($0, "title", "notes") }
        default: return []
        }
    }

    private static func historyWords(_ row: [String: JSONValue]) -> [String] {
        let origin = row["origin"]?.objectValue
        guard row["role"] == .string("user"), row["session_id"] != .string(Attention.stream), row["agent"] == nil,
              origin?["authored"] != .string("agent"), origin?["agent"] != .string("self") else { return [] }
        if let author = MessageAttribution.recorded(in: row) {
            switch author.speaker {
            case .owner, .person: break
            default: return []
            }
        } else if row["author"] != .string(ToolDispatcher.ownerAuthor) { return [] }
        return [row["text"], row["preview"], row["excerpt"]].compactMap { $0?.stringValue }
    }

    private static func conversationWords(_ conversation: [String: JSONValue]) -> [String] {
        guard let session = conversation["conversation_session_id"]?.nonblankString, session != Attention.stream,
              let messages = conversation["messages"]?.arrayValue else { return [] }
        return messages.compactMap { message in
            guard let row = message.objectValue, row["role"] == .string("user"),
                  let stamp = TranscriptRowStamp(json: row["stamp"]), stamp.source == nil,
                  !stamp.contact, stamp.steeredBy.isEmpty else { return nil }
            return row["text"]?.stringValue
        }
    }

    private static func keepWondering(_ run: ThoughtRun, response: ChatResponse?, cognition: NativeCognitionRuntime?,
                                      steeredBy: [String], evidence: Experience.Ref, dataRoot: URL) async throws -> Bool? {
        guard let hour = run.hour, let response, NativeCognitionRuntime.studioWanderQuestion(response.output) != nil else { return false }
        guard let cognition else { throw PersistenceCoreError.ioFailure("The hour's care owner is unavailable.") }
        do { return try await cognition.keepHourWondering(response.output, opportunity: hour, thought: evidence.id, steeredBy: steeredBy) }
        catch {
            await RepairOwed.owe(dataRoot, id: "hour:wondering:" + (run.thought.run ?? run.turnID), kind: .act,
                cause: [evidence.id], operation: "attention.hour.wondering", owner: "hour",
                words: error.localizedDescription, lever: "Read this thought's retained question and repair its care save.").value
            return nil
        }
    }

    private static func finishThought(_ state: Attention.BatchState, run: ThoughtRun, accepting: Bool, by evidence: Experience.Ref,
                                      terminal: Experience?, dataRoot: URL) async throws {
        try await Attention.finish(state.batch, reader: state.reader, status: accepting ? .completed : .stopped,
            by: evidence, terminal: terminal, dataRoot: dataRoot)
        if accepting { await EngineSleep.noteSurfacedRepairs(run.repairIDs, dataRoot: dataRoot) }
        await RepairOwed.settle(dataRoot, operation: "thought.settle:" + state.batch.deliveryID, evidence: evidence).value
    }

    static func stopThought(_ state: Attention.BatchState, run: ThoughtRun, dataRoot: URL) async throws {
        try await finishThought(state, run: run, accepting: false, by: .init(source: "thought", id: state.batch.deliveryID),
            terminal: nil, dataRoot: dataRoot)
    }

    func recoverUnstartedThoughts() async {
        do {
            let open = try await Attention.openBatches(on: Attention.stream, dataRoot: dataRoot)
            guard !open.isEmpty else { return }
            var referenced: Set<String> = []
            for id in try TurnCheckpoint.turnIds(dataRoot: dataRoot, sessionId: Attention.stream) {
                if let checkpoint = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: Attention.stream, turnId: id) {
                    referenced.formUnion(try checkpoint.attentionBatchIDs())
                }
            }
            for state in open where state.batch.deliveryID.hasPrefix("thought:") && !referenced.contains(state.batch.deliveryID) {
                let run = try Self.thoughtRun(state.batch)
                guard run.process != ExperienceStore.processID else { continue }
                let owner = state.reader ?? run.turnID
                do {
                    guard state.reader == nil else { throw ExperienceStore.LawError.unknown(owner) }
                    try await Self.stopThought(state, run: run, dataRoot: dataRoot)
                } catch { await Self.oweThought(state.batch.deliveryID, turnID: owner, error: error, dataRoot: dataRoot) }
            }
        } catch { oweRead(Attention.stream, error: error) }
    }

    static func oweThought(_ id: String, turnID: String, error: any Error, dataRoot: URL) async {
        await RepairOwed.owe(dataRoot, id: id, kind: .message, operation: "thought.settle:" + id, owner: id,
            words: "Thought \(id) still owes settlement: " + error.localizedDescription,
            nextCall: AbandonedTurnReconciler.repairCall(sessionId: Attention.stream, turnId: turnID)).value
    }
}
