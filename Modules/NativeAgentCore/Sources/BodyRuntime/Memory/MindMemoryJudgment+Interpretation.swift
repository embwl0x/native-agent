import Foundation
import NativeAgentCore
import MindCore
import NativeAgentShared
import ProviderRouting
import SenseCore
import DeskCore
import PersistenceCore
// Blueprint: | `MindMemoryJudgment+Interpretation.swift` | Run the selected after-turn digest and retain its checked answer |

extension MindMemoryJudgment {
    private static func fittingLongMemories(in text: String, route: JudgmentRoute, call: LLMCall,
        shorter: @Sendable (String) async throws -> String) async -> String {
        func length(_ statement: String) -> Int {
            statement.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines).count
        }
        guard var fields = try? JSONValue.decodeCompletion(text, as: [String: JSONValue].self),
              case .array(var memories)? = fields["memories"] else { return text }
        let long = memories.indices.filter { memories[$0].objectValue?["action"] != .string(MemoryManagerAction.ended.rawValue)
            && memories[$0].objectValue?["action"] != .string(MemoryManagerAction.restate.rawValue)
            && memories[$0].objectValue?["statement"]?.stringValue.map { length($0) > MemoryManagerLane.statementCap } == true }
        guard !long.isEmpty else { return text }
        var leftOut: [Int] = []
        var stopped = false
        var asked = 0
        for index in long {
            guard !stopped, asked < 2, case .object(var candidate) = memories[index],
                  candidate["action"] != .string(MemoryManagerAction.extend.rawValue),
                  let statement = candidate["statement"]?.stringValue else {
                leftOut.append(index); continue
            }
            asked += 1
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
                          factsEnabled: Bool, admitted: ModelAdmission, call: LLMCall) async throws -> AfterTurnInterpretation? {
        let route = Self.judgmentRoute(admitted: admitted)
        guard var turn = call.turn else {
            throw PartCallError(code: "door_unavailable", message: "The turn digest needs its originating turn.")
        }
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
        let personWords = TurnSecretRedactor.redactText(request.personWords)
        let properties = usesEvidenceArgument ? nil : program.schema.objectValue?["properties"]?.objectValue
        let system = try Self.digestSystem(request, context: context)
        var windowRoom: Int?
        if request.judges(.promises), !request.assistantMessage.isEmpty, !request.openMoments.isEmpty,
           let window = ContextBudgetPolicy.windowTokens(forModel: admitted.model, providerID: admitted.provider, dataRoot: root) {
            var sizing = call
            sizing.admission = admitted
            sizing.surface = route.surface
            let output = try await makeLLMClient().requestOutputTokens(model: admitted.model, call: sizing)
            let input = ContextBudgetPolicy.inputTokens(windowTokens: window, outputTokens: output)
            windowRoom = Int(Double(input) * ContextBudgetPolicy.transcriptCharactersPerToken) - system.combined.utf8.count
        }
        let evidence = try Self.digestEvidence(request, context: context, turn: turn, surface: call.surface,
            factsEnabled: factsEnabled, personWords: personWords, usesEvidenceArgument: usesEvidenceArgument, momentsApart: properties?["open_moments"] != nil,
            limit: program.inputLimit, windowRoom: windowRoom)
        let review = try await Self.review(request, evidence: evidence, factsEnabled: factsEnabled, call: call)
        let subject = request.origin != .person || request.careWake || request.settlesOnly || !request.judgmentRejections.isEmpty || call.purpose == "memory_held"
            ? nil : ConversationSubject.asked(call.session, dataRoot: root)
        let parse: @Sendable (JSONValue) throws -> AfterTurnInterpretation = { value in
            guard let object = value.objectValue else {
                throw route.failed(.missingSections, recovery: "The digest must return a judgment object.")
            }
            return try Self.parseInterpretation(object, request: request, context: context,
                evidence: evidence, review: review, personWords: personWords, factsEnabled: factsEnabled, route: route)
        }
        let digest = DigestPart(request: request, parse: parse) { prompt in
            let framed = [evidence.incoming, evidence.reply, evidence.openMoments, evidence.beliefTarget ?? ""]
                .map { usesEvidenceArgument ? $0 : EvidenceFrame.quoted($0, mark: evidence.mark) }
            let required = framed + [evidence.settlement] + evidence.memoryLines
            guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  required.allSatisfy({ $0.isEmpty || prompt.range(of: $0, options: .literal) != nil }) else {
                throw PartCallError(code: "bad_digest_policy", message: "The digest prompt must show the supplied exchange, open moments and prior statement each between the supplied marks, and the memory rows and settlement evidence intact.")
            }
            let repair = try Self.repairInstruction(request.judgmentRejections.filter { request.judges($0.key) })
            let omitted = AfterTurnPart.judged.filter { request.blockedJudgments[$0] != nil }.map(\.rawValue)
            let unavailable = omitted.isEmpty || !repair.isEmpty ? "" : "\n\nEvidence is unavailable for these parts. Omit them: " + omitted.joined(separator: ", ")
            let unshown = evidence.omitted.isEmpty ? ""
                : "\n\nNot shown, for lack of room: \(evidence.omitted). Treat what depends on them as uncertain."
            let judged = try await judgedText(prompt: prompt + unshown + repair + unavailable + review.prompt + (subject?.evidence ?? ""), system: system,
                purpose: call.purpose == "memory_held" ? "memory_held" : "memory_interpret",
                policyScope: .interpretation, route: route, call: call, correction: !repair.isEmpty)
            let text = !repair.isEmpty || !factsEnabled || !request.judges(.memories) ? judged : await Self.fittingLongMemories(in: judged, route: route, call: call) { statement in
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
                return DigestPart.Answer(value: value, judgment: try parse(value))
            }
        }
        turn[DigestPart.Key.self] = digest
        let origin = "background:memory-digest"
        let result = try await NativeAgentEngine.forRoot(root).withPartDoor(
            envelope: .native(origin), fileAccess: turn.fileAccess ?? "auto",
            turn: turn.with(\.peerSteering, nil)
        ) { door in
            await TurnTraceContext.$automaticOrigin.withValue(origin) {
                await parts.call(id: DigestPart.id, input: evidence.input, requiredFingerprint: version,
                    within: .init(actions: [], capabilities: [.model]), invocation: door.invocation, as: JSONValue.self)
            }
        }
        let kept = await digest.judgment
        switch result {
        case .success: break
        case .failure(let error) where error.code == "cancelled":
            if let kept { return kept }
            throw CancellationError()
        case .failure(let error) where error.code == "digest_parts_owed":
            guard kept != nil else { throw error }
        case .failure(let error):
            if let failure = await digest.modelFailure {
                guard !request.judgmentRejections.isEmpty, failure.reason.isJudgmentRejection || failure.reason == .refused else { throw failure }
                var refused = AfterTurnInterpretation(memories: [], affect: .init(), caring: .none,
                    appAuthored: request.appAuthored, model: failure.model, surface: failure.surface, redactedQuotes: true)
                let reason = String(TurnSecretRedactor.redactText(failure.validationDetail ?? failure.recovery).prefix(480))
                for part in request.judgmentRejections.keys {
                    refused.reject(part, detail: request.blockedJudgments[part] ?? reason)
                }
                refused.finishCorrection(request)
                return refused
            }
            throw error
        }
        guard let judgment = kept else {
            throw PartCallError(code: "bad_digest_policy", message: "The digest did not settle a verified judgment.")
        }
        if let subject, !Task.isCancelled { await ConversationSubject.take(digest.subject, for: subject, dataRoot: root) }
        return judgment
    }


    actor DigestPart {
        enum Key: NativeAgentCore.TurnPart { static let unset: DigestPart? = nil }
        static let id = AbilityStore.turnDigestID
        private let request: MemoryManagerRequest
        private let parse: @Sendable (JSONValue) throws -> AfterTurnInterpretation
        struct Answer: Sendable {
            let value: JSONValue
            let judgment: AfterTurnInterpretation
        }

        private let model: @Sendable (String) async throws -> Answer
        private var started = false
        private var answer: Answer?
        private(set) var modelFailure: AfterTurnMemoryFailure?
        private(set) var judgment: AfterTurnInterpretation?

        init(request: MemoryManagerRequest, parse: @escaping @Sendable (JSONValue) throws -> AfterTurnInterpretation,
             model: @escaping @Sendable (String) async throws -> Answer) {
            self.request = request
            self.parse = parse
            self.model = model
        }

        var subject: String? { answer?.value.objectValue?["subject"]?.stringValue }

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
                let response = try await model(prompt)
                answer = response
                return response.value
            } catch {
                modelFailure = error as? AfterTurnMemoryFailure
                throw error
            }
        }

        func verify(_ value: JSONValue) throws -> AfterTurnInterpretation {
            guard let answer, value.objectValue?["status"] != .string("refused") else {
                throw PartCallError(code: "bad_digest_policy", message: "The digest must return its proposed judgment after an accepted Memory answer.")
            }
            var returned = value.objectValue
            returned?["leaned"] = answer.value.objectValue?["leaned"]
            var verified = try parse(returned.map(JSONValue.object) ?? value)
            for (part, detail) in answer.judgment.rejections ?? [:] {
                verified.reject(part, detail: detail)
            }
            if !request.judgmentRejections.isEmpty, let faults = answer.judgment.careFaults {
                let kept = verified.careFaults ?? []
                verified.careFaults = kept + faults.filter { !kept.contains($0) }
            }
            verified.finishCorrection(request)
            return verified
        }

        func keep(_ judgment: AfterTurnInterpretation) { self.judgment = judgment }
    }
}
