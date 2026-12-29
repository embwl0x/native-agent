import Foundation
import DeskCore
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MindStream+Settlement.swift` | Thought claims and checked completion from live, steered and recovered turns. Only source words from the successful reads of a thought no untrusted voice steers reach open questions. |

extension MindStream {
    struct ThoughtRun: NativeAgentCore.TurnPart, Codable, Sendable {
        static let unset: ThoughtRun? = nil
        let turnID: String
        let startedAt: Date
        let process: String
        let thought: Thought
        let opening: JSONValue
        let earlierSources: [String]
        var mindEpoch: UInt64? = nil
        var trialsTold: [EngineSleep.TrialTold]? = nil
        var look: CognitiveCare.Look? = nil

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
        guard try await Attention.claim(state.batch, reader: turn.id, dataRoot: turn.dataRoot) else {
            throw ExperienceStore.LawError.otherAttempt(id, turn.id)
        }
        await HeldSends.delivered(HeldSends.answers(inNews: members), via: "news", dataRoot: turn.dataRoot)
    }

    private static func checkWork(_ state: Attention.BatchState, run: String, words: String, reader: Turn) throws {
        let id = state.batch.deliveryID
        guard id.hasPrefix("return:"), run == CausalTransitionEvidence.opaqueIdentity(id),
              state.reader == run, state.end == nil || state.end?.status == .completed,
              SHA256Hex.of(utf8: words) == state.batch.digest else {
            throw ExperienceStore.LawError.otherAttempt(id, reader.id)
        }
    }

    private static func workMembers(_ batch: Attention.Batch, reader: Turn) async throws -> [Experience] {
        let members = try await Attention.members(of: batch, dataRoot: reader.dataRoot)
        guard !members.isEmpty, members.allSatisfy(workEvidence), try returnDigest(members) == batch.digest else {
            throw ExperienceStore.LawError.otherAttempt(batch.deliveryID, reader.id)
        }
        return members
    }

    static func readWork(_ id: String, run: String, words: String, on session: String, reader: Turn) async throws {
        let state = try await requiredBatch(id, on: session, dataRoot: reader.dataRoot)
        try checkWork(state, run: run, words: words, reader: reader)
        for member in try await workMembers(state.batch, reader: reader) { member.happening?.tell(reader) }
    }

    static func claimSteeredArrivals(in checkpoint: TurnCheckpoint, reader: Turn, runs: Set<String>? = nil,
                                     writer: TurnCheckpointWriter? = nil) async throws {
        for arrival in try checkpoint.attentionArrivals() where runs?.contains(arrival.runID) != false {
            let state = try await requiredBatch(arrival.id, on: checkpoint.sessionId, dataRoot: reader.dataRoot)
            if checkpoint.sessionId != Attention.stream {
                try checkWork(state, run: arrival.runID, words: arrival.words, reader: reader)
                continue
            }
            let run = try thoughtRun(state.batch)
            guard run.turnID == arrival.turnID, run.thought.run == arrival.runID, SHA256Hex.of(utf8: arrival.words) == state.batch.digest else {
                throw ExperienceStore.LawError.reused(arrival.id)
            }
            if writer != nil, state.reader == reader.id, state.end == nil { continue }
            if state.end?.status != .completed || state.reader != reader.id {
                try Task.checkCancellation()
                _ = try requireThoughtOpening(state.batch, turnID: arrival.turnID, runID: arrival.runID, dataRoot: reader.dataRoot)
                if state.reader == nil { try await writer?.saveForClaim() }
                guard try await Attention.claim(state.batch, reader: reader.id, dataRoot: reader.dataRoot) else {
                    throw ExperienceStore.LawError.otherAttempt(arrival.id, reader.id)
                }
            }
        }
    }

    static func restoreThought(_ checkpoint: TurnCheckpoint, turn: Turn) async throws -> Turn {
        guard let id = checkpoint.attentionBatchID else { return turn }
        let state = try await requiredBatch(id, on: checkpoint.sessionId, dataRoot: turn.dataRoot)
        let run = try thoughtRun(state.batch)
        guard state.end == nil, run.turnID == turn.id, run.thought.run == turn.run, state.reader == nil || state.reader == turn.id else {
            throw ExperienceStore.LawError.otherAttempt(id, turn.id)
        }
        var turn = turn
        turn.ownWork = checkpoint.ownWork ?? true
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

    static func finishConfirmedArrivals(_ ids: Set<String>, in checkpoint: TurnCheckpoint, reader: Turn) async throws {
        let session = checkpoint.sessionId
        guard checkpoint.runId == reader.run, checkpoint.turnId == reader.id, ids.isSubset(of: checkpoint.attentionDeliveries ?? []) else {
            throw ExperienceStore.LawError.otherAttempt(checkpoint.runId, reader.id)
        }
        let arrivals = try checkpoint.attentionArrivals()
        for id in ids.sorted() {
            let state = try await requiredBatch(id, on: session, dataRoot: reader.dataRoot)
            if session == Attention.stream {
                try await finishSteeredThought(state, in: checkpoint, reader: reader)
            } else {
                let batch = state.batch
                let run = CausalTransitionEvidence.opaqueIdentity(id)
                let evidence = Experience.Ref(source: "turn", id: reader.run)
                guard let arrival = arrivals.first(where: { $0.id == id }) else {
                    throw ExperienceStore.LawError.otherAttempt(id, reader.id)
                }
                try checkWork(state, run: arrival.runID, words: arrival.words, reader: reader)
                if let end = state.end {
                    guard end.status == .completed, end.evidence == evidence else { throw ExperienceStore.LawError.secondOutcome(id) }
                    continue
                }
                _ = try await workMembers(batch, reader: reader)
                try await Attention.finish(batch, reader: run, status: .completed, by: evidence, dataRoot: reader.dataRoot)
            }
        }
    }

    private static func finishSteeredThought(_ saved: Attention.BatchState, in checkpoint: TurnCheckpoint, reader: Turn) async throws {
        let run = try thoughtRun(saved.batch)
        var state = saved
        if state.reader == nil, state.end == nil, run.turnID != reader.id, let runID = run.thought.run {
            try await claimSteeredArrivals(in: checkpoint, reader: reader, runs: [runID])
            state = try await requiredBatch(saved.batch.deliveryID, on: checkpoint.sessionId, dataRoot: reader.dataRoot)
        }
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
        guard turn.session == Attention.stream else {
            if let checkpoint, let ids = checkpoint.attentionDeliveries, !ids.isEmpty {
                try await finishConfirmedArrivals(ids, in: checkpoint, reader: turn)
            }
            return
        }
        let root = turn.dataRoot
        _ = try checkpoint?.attentionBatchIDs()
        var failures: [String] = []
        for arrival in try checkpoint?.attentionArrivals() ?? [] {
            do {
                let state = try await requiredBatch(arrival.id, on: Attention.stream, dataRoot: root)
                let run = try thoughtRun(state.batch)
                guard run.turnID == arrival.turnID, run.thought.run == arrival.runID,
                      SHA256Hex.of(utf8: arrival.words) == state.batch.digest else { throw ExperienceStore.LawError.reused(arrival.id) }
                if let checkpoint, checkpoint.attentionDeliveries?.contains(arrival.id) == true {
                    try await finishSteeredThought(state, in: checkpoint, reader: turn)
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
        let silent = run.opening.objectValue?["noop"]?.objectValue?["silent"] == .bool(true)
        let observed: Thought.Outcome
        if state.reader != nil, status == .completed || status == .failed || status == .stopped {
            observed = try await Attention.outcome(turnID: turn.id, startedAt: run.startedAt, dataRoot: root,
                withheld: silent && response?.isSilentCompletion == true)
        } else { observed = .failed }
        let accepting = status == .completed || status == .waiting || observed == .hit
        if accepting, state.reader != turn.id {
            throw ExperienceStore.LawError.otherAttempt(state.batch.deliveryID, turn.id)
        }
        let outcome: Thought.Outcome = status == .completed ? observed : .failed
        let compares = status == .completed && steeredBy.allSatisfy { PeerDataTaint.ownerTrusts(root, $0) }
        let claims = compares ? try await readClaims(by: turn, thought: id) : []
        var recorded = run.thought
        if response?.isSilentCompletion != true || !claims.isEmpty || !steeredBy.isEmpty { recorded.quietEvidence = nil }
        let terminal = Experience(id: id, kind: .thought, cause: run.thought.happenings,
            evidence: [.init(source: "turn", id: turn.run)], outcome: .init(thought: outcome),
            addressedTo: ["conversation:" + Attention.stream], claims: claims, thought: recorded, steeredBy: steeredBy)
        if status == .completed, steeredBy.isEmpty, !turn.careWakes.isEmpty {
            try await cognition?.settleProjects(closedBy: turn.id, in: Attention.stream)
        }
        try await finishThought(state, run: run, accepting: accepting, by: evidence, terminal: terminal, dataRoot: root)
        if compares, let cognition {
            if outcome.isEvidence, let look = run.look, let epoch = run.mindEpoch {
                do { try await cognition.substrate.considered(look, epoch: epoch) }
                catch { nativeLog("MindStream: what I considered could not be kept: %@", error.localizedDescription) }
            }
            await compare(terminal, run: run, cognition: cognition)
            await cognition.caresSourceChanged()
        }
    }

    private static func finishThought(_ state: Attention.BatchState, run: ThoughtRun, accepting: Bool, by evidence: Experience.Ref,
                                      terminal: Experience?, dataRoot: URL) async throws {
        try await Attention.finish(state.batch, reader: state.reader, status: accepting ? .completed : .stopped,
            by: evidence, terminal: terminal, dataRoot: dataRoot)
        if accepting {
            EngineSleep.noteTold(run.trialsTold ?? [], dataRoot: dataRoot)
        }
    }

    static func stopThought(_ state: Attention.BatchState, run: ThoughtRun, terminal: Experience? = nil, dataRoot: URL) async throws {
        try await finishThought(state, run: run, accepting: false, by: .init(source: "thought", id: state.batch.deliveryID),
            terminal: terminal, dataRoot: dataRoot)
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
                do {
                    let run = try Self.thoughtRun(state.batch)
                    guard run.process != ExperienceStore.processID else { continue }
                    try await Self.stopThought(state, run: run, dataRoot: dataRoot)
                } catch { nativeLog("MindStream: %@ could not be ended: %@", state.batch.deliveryID, error.localizedDescription) }
            }
        } catch { nativeLog("MindStream: the open thoughts could not be read: %@", error.localizedDescription) }
    }
}
