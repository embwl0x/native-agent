import Foundation
import NativeAgentCore
import MindCore
import NativeAgentShared
import ProviderRouting
import SenseCore
import DeskCore
import PersistenceCore
// Blueprint: | `MindMemoryJudgment+Interpretation.swift` | Interpret one moment and validate its returned judgment |

extension MindMemoryJudgment {
    private static func fittingLongMemories(in text: String, route: JudgmentRoute, call: LLMCall,
        shorter: @Sendable (String) async throws -> String) async -> String {
        func length(_ statement: String) -> Int {
            statement.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines).count
        }
        guard var fields = try? JSONValue.decodeCompletion(text, as: [String: JSONValue].self),
              case .array(var memories)? = fields["memories"] else { return text }
        let long = memories.indices.filter { memories[$0].objectValue?["statement"]?.stringValue.map { length($0) > MemoryManagerLane.statementCap } == true }
        guard !long.isEmpty else { return text }
        var leftOut: [Int] = []
        var stopped = false
        for (asked, index) in long.enumerated() {
            guard !stopped, asked < 2, case .object(var candidate) = memories[index], let statement = candidate["statement"]?.stringValue else {
                leftOut.append(index); continue
            }
            // A retry that fails or is stopped costs only its own candidate: what the judgment already produced still lands.
            guard let said = try? await shorter(statement).trimmingCharacters(in: .whitespacesAndNewlines) else {
                stopped = Task.isCancelled
                leftOut.append(index); continue
            }
            if (MemoryManagerLane.statementFloor...MemoryManagerLane.statementCap).contains(length(said)) {
                candidate["statement"] = .string(said)
                memories[index] = .object(candidate)
            } else { leftOut.append(index) }
        }
        for index in leftOut.sorted(by: >) { memories.remove(at: index) }
        if !leftOut.isEmpty {
            TurnTraceBus.fire(TurnTraceEvent(turnId: call.turn?.id ?? TurnTraceContext.turnId ?? "unknown",
                kind: "memory.rejected", sessionId: call.session, surface: route.surface,
                payload: .object(["purpose": .string(call.purpose), "reason": .string("statement_over_bound"),
                    "left_out": .int(Int64(leftOut.count)),
                    "complaint": .string("memory candidates over \(MemoryManagerLane.statementCap) characters were left out of this judgment")]),
                turn: call.turn))
        }
        fields["memories"] = .array(memories)
        guard let data = try? JSONValue.object(fields).serializedData(pretty: false) else { return text }
        return String(decoding: data, as: UTF8.self)
    }


    public func interpret(_ request: MemoryManagerRequest, context: AfterTurnContext?,
                          factsEnabled: Bool, call: LLMCall) async throws -> AfterTurnInterpretation? {
        let route = try await Self.judgmentRoute()
        guard var turn = call.turn else {
            throw PartCallError(code: "door_unavailable", message: "The turn digest needs its originating turn.")
        }
        // An after-turn moment can carry a turn rebuilt from its record, which has no part catalog of its own.
        if turn[AppActionBinding.Parts.self] == nil {
            let catalogRoot = turn.dataRoot
            turn[AppActionBinding.Parts.self] = { try NativeAgentEngine.forRoot(catalogRoot).partBinding($0, $1) }
        }
        let root = turn.dataRoot
        let parts = Parts(root: root)
        let program: OwnedProgram, version: String
        do {
            guard let selected = try parts.abilities.selectedPart(DigestPart.id), let file = selected.file,
                  let fingerprint = selected.row["codeFingerprint"]?.stringValue else {
                throw Parts.missing(DigestPart.id)
            }
            let candidate = try parts.store.selection(file).candidate
            guard candidate.digest == fingerprint else {
                throw Parts.revisionFailure("state_changed", "The selected digest contract changed.", id: DigestPart.id)
            }
            program = candidate.program
            version = fingerprint
        } catch {
            if error is CancellationError { throw error }
            throw PartCallError(code: (error as? ToolFailureError)?.code ?? (error as? SenseFailure)?.code ?? "digest_selection",
                message: error.localizedDescription)
        }
        let usesEvidenceArgument = if case .array(let required)? = program.schema.objectValue?["required"] {
            required.contains(.string("evidence"))
        } else { false }
        let acts = request.completedActs.map(\.digestEvidence)
        let personWords = TurnSecretRedactor.redactText(request.personWords)
        let momentsApart = !usesEvidenceArgument && program.schema.objectValue?["properties"]?.objectValue?["open_moments"] != nil
        let evidence = try Self.digestEvidence(request, context: context, turn: turn, surface: call.surface,
            factsEnabled: factsEnabled, acts: acts, personWords: personWords, usesEvidenceArgument: usesEvidenceArgument, momentsApart: momentsApart,
            limit: program.inputLimit)
        let system = try Self.digestSystem(request, context: context)
        let parse: @Sendable (JSONValue) throws -> AfterTurnInterpretation = { value in
            guard let object = value.objectValue else {
                throw route.failed(.missingSections, recovery: "The digest must return a judgment object.")
            }
            return try Self.parseInterpretation(object, request: request, context: context,
                evidence: evidence, personWords: personWords, acts: acts, factsEnabled: factsEnabled, route: route)
        }
        let digest = DigestPart(parse: parse) { prompt in
            let required = [evidence.incoming, evidence.reply, evidence.settlement, evidence.openMoments, evidence.beliefTarget ?? ""]
                + evidence.memoryLines
            guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  required.allSatisfy({ $0.isEmpty || prompt.range(of: $0, options: .literal) != nil }) else {
                throw PartCallError(code: "bad_digest_policy", message: "The digest prompt must show the supplied exchange, prior statement, memory rows and settlement evidence intact.")
            }
            let judged = try await judgedText(prompt: prompt, system: system,
                purpose: call.purpose == "memory_held" ? "memory_held" : "memory_interpret",
                policyScope: .interpretation, route: route, call: call)
            // One over-long memory does not fail the rest of the judgment: the agent's model says it again in one sentence, and one that still does not fit
            // is left out and named. It is never clipped.
            let memoriesAllowed = factsEnabled && !request.careWake && !request.settlesOnly
            let text = !memoriesAllowed ? judged : await Self.fittingLongMemories(in: judged, route: route, call: call) { statement in
                try await self.judgedText(
                    prompt: statement,
                    system: SystemPromptSegments(stable: "You are given one statement. Say it as one plain sentence of at most "
                        + "\(MemoryManagerLane.statementCap) characters, keeping its meaning. Return only that sentence: no JSON, no quotes, no comment.",
                        dynamic: ""),
                    purpose: call.purpose == "memory_held" ? "memory_held" : "memory_interpret",
                    policyScope: .interpretation, route: route, call: call)
            }
            return try await Self.settledObject(text: text, route: route, call: call) { fields in
                let value = JSONValue.object(fields)
                _ = try parse(value)
                return value
            }
        }
        turn[DigestPart.Key.self] = digest
        // The agent's own pass over a finished exchange, model-only: it runs as the agent's own work, never as an act the exchange's door asked for.
        // Under that door's envelope or its peer steering a remote exchange carded it for the user, and an approved card could not run it (it
        // needs this turn).
        let result = try await NativeAgentEngine.forRoot(root).withPartDoor(
            envelope: TurnEnvelope.native("background:memory-digest"), fileAccess: turn.fileAccess ?? "auto",
            turn: turn.with(\.peerSteering, nil)
        ) { door in
            await parts.call(id: DigestPart.id, input: evidence.input, requiredFingerprint: version,
                within: .init(actions: [], capabilities: [.model]), invocation: door.invocation, as: JSONValue.self)
        }
        switch result {
        case .success:
            guard let judgment = await digest.judgment else {
                throw PartCallError(code: "bad_digest_policy", message: "The digest did not settle a verified judgment.")
            }
            return judgment
        case .failure(let error) where error.code == "cancelled":
            if let judgment = await digest.judgment { return judgment }
            throw CancellationError()
        case .failure(let error):
            if let failure = await digest.modelFailure { throw failure }
            throw error
        }
    }


    private static func parseInterpretation(_ fields: [String: JSONValue], request: MemoryManagerRequest,
                                            context: AfterTurnContext?, evidence: DigestEvidence, personWords: String,
                                            acts: [MemoryManagerAct], factsEnabled: Bool, route: JudgmentRoute) throws -> AfterTurnInterpretation {
        func failed(_ reason: AfterTurnMemoryFailure.Reason, _ complaint: String) -> AfterTurnMemoryFailure {
            route.failed(reason, recovery: complaint)
        }
        let allowed: Set<String> = ["memories", "affect", "caring", "cares", "promises", "settled",
            "appAuthored", "model", "surface", "careFaults", "redactedQuotes"]
        let authority: [String: JSONValue] = ["appAuthored": .bool(request.appAuthored),
            "model": .string(route.model), "surface": .string(route.surface), "redactedQuotes": .bool(true)]
        guard Set(fields.keys).isSubset(of: allowed),
              authority.allSatisfy({ fields[$0.key] == nil || fields[$0.key] == $0.value }) else {
            throw failed(.missingSections, "The digest returned unknown fields or contradicted Swift's provenance or route.")
        }
        let object = fields.mapValues(\.foundationObject)
        let reply = evidence.reply
        guard let memoriesValue = object["memories"] as? [Any],
              object.keys.contains("caring"), object.keys.contains("affect") else {
            throw failed(.missingSections, "memories must be an array; caring and affect must be present.")
        }
        guard let caringObject = object["caring"] as? [String: Any],
              let caring = CaringAppraisalLane.parse(caringObject) else { throw failed(.invalidCaring, "caring must be a valid caring appraisal.") }
        guard let affectObject = object["affect"] as? [String: Any] else { throw failed(.invalidAffect, "affect must be an object.") }
        var affect: CognitiveSubstrate.AffectAppraisal
        do {
            let affectData = try JSONSerialization.data(withJSONObject: affectObject)
            affect = try JSONDecoder().decode(CognitiveSubstrate.AffectAppraisal.self, from: affectData)
        } catch { throw route.failed(.invalidAffect, recovery: String(describing: error)) }
        if let choice = affect.chosenRegister {
            guard reply.contains(choice.source) else {
                throw failed(.invalidAffect, "affect.chosenRegister.source must quote the assistant reply.")
            }
        }
        if let feeling = affect.feeling {
            let quoted = MemoryManagerPromise.quoted(feeling.quote, in: reply)
                || (!request.appAuthored && MemoryManagerPromise.quoted(feeling.quote, in: evidence.incoming))
            if request.settlesOnly || request.careWake || !quoted { affect.feeling = nil }
        }
        if let reaction = affect.beliefReaction {
            if evidence.beliefTarget.map({ MemoryManagerPromise.quoted(reaction.statement, in: $0) }) != true
                || !MemoryManagerPromise.quoted(reaction.evidence, in: evidence.incoming) { affect.beliefReaction = nil }
        }
        let allowsPromises = !request.settlesOnly && !request.careWake
        let allowsMemories = allowsPromises && factsEnabled
        guard allowsMemories || memoriesValue.isEmpty else {
            throw failed(.invalidMemories, "This digest must leave memories empty when facts are disabled.")
        }
        guard allowsPromises || fields["promises"] == nil || fields["promises"] == .array([]) else {
            throw failed(.invalidMemories, "A care wake or settlement-only digest must leave promises empty.")
        }
        var memories: [MemoryManagerDecision] = []
        var memoryFaults: [String] = []
        if allowsMemories {
            do { memories = try MemoryManagerLane.parse(memoriesValue) }
            catch { throw route.failed(.invalidMemories, recovery: String(describing: error)) }
            // One memory that fails its own check is left out and named; it is never admitted, and it no longer costs the rest of the judgment.
            memories = memories.filter { memory in
                guard memory.action != .skip else { return true }
                if memory.action == .update, memory.updatesId.map(evidence.shownMemoryIDs.contains) != true {
                    memoryFaults.append("a memory update named no shown memory and was left out")
                    return false
                }
                if let grounding = memory.grounding, grounding.eligible,
                   !MemoryManagerPromise.quoted(grounding.evidence, in: grounding.source == .incoming ? evidence.incoming : reply) {
                    memoryFaults.append("a memory did not quote its source in this exchange and was left out")
                    return false
                }
                return true
            }
        }
        var cares: [CognitiveCareJudgment] = []
        var careFaults: [String] = []
        if !request.settlesOnly, let shown = context?.cares, !shown.isEmpty {
            guard let parsed = CognitiveCareJudgment.parse(object["cares"], shown: shown, reply: reply,
                                                          personReplyAt: request.personReplyAt) else {
                throw failed(.invalidCares, "cares must be an array.")
            }
            careFaults = parsed.faults
            cares = request.careWake ? parsed.judgments.filter {
                guard $0.by.current == .agent, case .existing = $0.target else { return false }
                return true
            } : parsed.judgments
        } else if fields["cares"] != nil, fields["cares"] != .array([]) {
            throw failed(.invalidCares, "A digest without shown cares must leave cares empty.")
        }
        if let faults = fields["careFaults"], faults != .array(careFaults.map(JSONValue.string)) {
            throw failed(.invalidCares, "The digest returned care faults that differ from Swift's validation.")
        }
        // Named in the same place the agent's faulty care entries are, by what was wrong and never by its text.
        careFaults += memoryFaults
        var promises: [MemoryManagerPromise] = []
        if allowsPromises {
            do { promises = try MemoryManagerPromise.parse(object["promises"], reply: reply) }
            catch { throw route.failed(.invalidMemories, recovery: "Invalid promises section: \(error)") }
        }
        guard let rows = object["settled"] as? [[String: Any]] else {
            throw route.failed(.missingSections, recovery: "settled must be an array of evidence-backed outcomes.")
        }
        var settled: [MemoryManagerSettlement] = []
        var settledIDs: Set<String> = []
        for row in rows {
            guard let id = row["id"] as? String, let item = request.openMoments.first(where: { $0.handle == id }),
                  MyQueue.entry(item) != nil, settledIDs.insert(id).inserted,
                  let source = row["source"] as? String, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let outcomeText = row["outcome"] as? String,
                  let outcome = MemoryManagerSettlement.Outcome(rawValue: outcomeText),
                  let reason = row["reason"] as? String, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw route.failed(.invalidMemories,
                    recovery: "Settlement requires one shown open moment id, done or let_go, a reason and exact evidence from this turn.")
            }
            let evidence: MemoryManagerSettlement.Evidence
            switch row["basis"] as? String {
            case "person_words":
                guard personWords.contains(source), row["act_id"] == nil else {
                    throw route.failed(.invalidMemories, recovery: "User settlement requires an exact person_words quote and no act_id.")
                }
                evidence = .personWords(source)
            case "act":
                guard outcome == .done, let actID = row["act_id"] as? String,
                      let act = acts.first(where: { $0.id == actID }), act.contains(source) else {
                    throw route.failed(.invalidMemories, recovery: "Act settlement requires done and exact evidence from a shown completed act_id.")
                }
                evidence = .act(id: actID, source: source)
            case "reply":
                // Saying it is the deed only for a moment that ends once; a rhythm or standing step outlives one saying.
                guard outcome == .done, request.replyDelivered, row["act_id"] == nil,
                      MemoryManagerPromise.quoted(source, in: reply),
                      let step = MyQueue.entry(item)?.step, step.rhythm == nil, MyQueue.Until(step.until) != .standing else {
                    throw route.failed(.invalidMemories,
                        recovery: "Reply settlement requires done, a delivered reply, its exact quote, no act_id and a moment that ends once.")
                }
                evidence = .reply(source)
            default:
                throw route.failed(.invalidMemories,
                    recovery: "Settlement basis must be person_words, act or reply; unknown evidence leaves work open.")
            }
            settled.append(MemoryManagerSettlement(id: id, updatedAt: item.updatedAt, outcome: outcome, evidence: evidence, reason: reason))
        }
        return AfterTurnInterpretation(memories: memories, affect: affect, caring: caring,
                                       cares: cares, careFaults: careFaults,
                                       promises: promises, settled: settled,
                                       appAuthored: request.appAuthored, model: route.model, surface: route.surface, redactedQuotes: true)
    }

    actor DigestPart {
        enum Key: NativeAgentCore.TurnPart { static let unset: DigestPart? = nil }
        static let id = "native-turn-digest"
        private let parse: @Sendable (JSONValue) throws -> AfterTurnInterpretation
        private let model: @Sendable (String) async throws -> JSONValue
        private var started = false
        private var answered = false
        private(set) var modelFailure: AfterTurnMemoryFailure?
        private(set) var judgment: AfterTurnInterpretation?

        init(parse: @escaping @Sendable (JSONValue) throws -> AfterTurnInterpretation,
             model: @escaping @Sendable (String) async throws -> JSONValue) {
            self.parse = parse
            self.model = model
        }

        static func helperUnavailable(_ code: String) -> Bool {
            ["busy", "spawn_busy", "spawn_failed", "helper_unavailable", "helper_missing", "helper_not_executable", "crashed"].contains(code)
        }

        func judge(_ arguments: [String: JSONValue]) async throws -> JSONValue {
            guard !started, arguments.count == 2, arguments["purpose"] == .string("turn_digest"),
                  let prompt = arguments["prompt"]?.stringValue else {
                throw PartCallError(code: "bad_digest_policy", message: "The digest may call the Memory route once with purpose turn_digest and a prompt.")
            }
            started = true
            do {
                let value = try await model(prompt)
                answered = true
                return value
            } catch {
                modelFailure = error as? AfterTurnMemoryFailure
                throw error
            }
        }

        func verify(_ value: JSONValue) throws -> AfterTurnInterpretation {
            guard answered, value.objectValue?["status"] != .string("refused") else {
                throw PartCallError(code: "bad_digest_policy", message: "The digest must return its proposed judgment after an accepted Memory answer.")
            }
            return try parse(value)
        }

        func keep(_ judgment: AfterTurnInterpretation) { self.judgment = judgment }
    }
}
