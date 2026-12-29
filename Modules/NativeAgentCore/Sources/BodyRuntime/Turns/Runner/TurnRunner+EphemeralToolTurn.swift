import NativeAgentShared
import SenseCore
import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `TurnRunner+EphemeralToolTurn.swift` | Part and ephemeral turns stamp heard and answer births through success and failure |

extension TurnRunner {
    private static func privateThought(_ id: String, from parent: Turn) -> Turn {
        var thought = parent.derived(id: id, run: id)
        thought[ChatTurnSteering.Speech.self] = nil
        return thought
    }

    public func runPartToolTurn(messages: [LLMMessage], surface requestedSurface: String? = nil, turn: Turn, work: ChatTurnWork,
        call: LLMCall) async throws -> String {
        let surface = requestedSurface ?? call.surface
        guard !surface.isEmpty else {
            throw ChatOrchestrationError.underlying("A part thought needs an existing admitted routing surface.")
        }
        if let requestedSurface, !MODEL_SURFACES.contains(canonicalRoutingSurface(requestedSurface)) {
            throw ChatOrchestrationError.underlying("A part thought can select only an existing routing surface.")
        }
        guard let last = messages.last, last.role == .user else {
            throw ChatOrchestrationError.underlying("A thought that can call app ends its messages with a user prompt.")
        }
        @Sendable func text(_ message: LLMMessage) -> String {
            message.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
        }
        var reach = TurnReach()
        let system = messages.prefix { $0.role == .system }
        reach.guidance = system.map(text).joined(separator: "\n\n")
        let history = messages.dropFirst(system.count).dropLast()
        let names = try await tools.listAvailableTools(turn: turn, surface: surface)
        let schemas = try await tools.listAvailableToolSchemas(named: Set(names), turn: turn, surface: surface)
        let run: @Sendable (Turn) async throws -> String = { [self, reach] turn in
            guard let model = turn.admission?.model, let client = turn.client else {
                throw ChatOrchestrationError.underlying("The part thought has no admitted model.")
            }
            let pictures = last.content.filter { if case .image = $0 { true } else { false } }
            let earlier = history.map { LLMMessage(role: $0.role, content: TurnPictures.reading($0.content, by: turn)) }
            let context = TurnContext(surface: surface, personaDocs: [:], personaFingerprint: "", recalled: [],
                modelId: model, reasoningEffort: turn.admission?.reasoningEffort ?? "",
                providerId: turn.admission?.provider, serviceTier: turn.admission?.serviceTier,
                toolsAvailable: names, userMessage: text(last), toolSchemas: schemas,
                imageBlocks: TurnPictures.reading(pictures, by: turn), historyMessages: earlier, turnReach: reach)
            let thought = UUID().uuidString
            let root = dataRoot
            let cause = turn.id
            let heard = Experience(id: thought, kind: .heard, cause: [cause], evidence: [.init(source: "door", id: surface)],
                face: Self.face(text(last), [], from: "self"), addressedTo: ["self"], owes: ["answer": .init(to: "caller")], steeredBy: turn.steeringStamp())
            let began = ExperienceStore.record(root, thought, [.begin(heard)])
            await began.value
            let turn = Self.privateThought(thought, from: turn)
            let observation = ToolLoopTraceObservation()
            var produced: TurnEngineResult?
            let outcome: Result<TurnEngineResult, any Error>
            do {
            let result = try await holding(turn.with(\.observation, observation)) { turn in
            try await holding(work.with(\.thinking, true)) { work in
            try await TurnTraceContext.$turnId.withValue(thought) {
            try await holding(call.with(\.session, thought)) { call in
            try await holding(work.with(\.prefixTelemetry, .unmeasuredRequestShape)) { work in
            try await holding(turn.with(\.offeredTools, Set(names))) { turn in
            try await holding(turn.with(\.replyChoices, nil)) { turn in
            try await holding(work.with(\.journal, nil)) { work in
            try await holding(work.with(\.checkpoint, nil)) { work in
            try await holding(turn.with(\.execution, ChatTurnExecution())) { turn in
                try await engine.executeTurnWithStreamingToolLoop(surface: surface, userMessage: text(last),
                    toolSessionId: turn.verifiedSessionID, llm: client,
                    tools: tools,
                    context: LazyContextBox(prepared: context), fileAccess: turn.fileAccess ?? "auto", turn: turn, work: work, call: call)
            } } } } } } } } } }
            produced = result
            guard result.completionState == .completed else {
                throw EphemeralToolTurnIncomplete(output: result.reply, reason: "The part thought did not complete.")
            }
            try Task.checkCancellation()
            outcome = .success(result)
            } catch {
                outcome = .failure(error)
            }
            switch outcome {
            case .success(let result):
                _ = try await Self.settleEphemeralAnswer(runID: thought, output: result.reply,
                    dispatches: result.toolDispatches, state: .completed, dataRoot: root, turn: turn)
                return result.reply
            case .failure(let error):
                let failure = Self.ephemeralFailure(error, produced: produced, observation: observation)
                do {
                    _ = try await Self.settleEphemeralAnswer(runID: thought, output: failure.output,
                        dispatches: produced?.toolDispatches ?? observation.toolDispatches,
                        state: failure.state, dataRoot: root, turn: turn)
                } catch let settlement {
                    nativeLog("Part thought %@ settlement failed after its own failure: %@", thought, settlement.localizedDescription)
                }
                throw failure.error
            }
        }
        if requestedSurface == nil, turn.admission?.model != nil { return try await run(turn) }
        let route = try await engine.router.checkedRoutingSnapshot().routeAdmission(for: surface,
            choice: requestedSurface == nil ? turn.providerChoice : nil)
        return try await withModelContext(route, turn: turn, run)
    }

    public func runEphemeralToolTurn(
        message: String,
        fileAccess: String = "read_only",
        persona: String? = nil,
        surface: String,
        providerAdmission: (@Sendable () async throws -> Void)? = nil,
        purpose: String = "other",
        turn: Turn, work: ChatTurnWork
    ) async throws -> ChatResponse {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw ChatOrchestrationError.emptyMessage
        }

        let runId = Turn.mintID()
        let parentID = turn.id
        let projectionSessionId = "ephemeral:\(surface):\(runId)"
        let thoughtTurn = Self.privateThought(runId, from: turn).with(\.session, nil)
        let prepare = { [self] (turn: Turn) async throws in
            let context = try await engine.buildTurnContext(
                surface: surface,
                userMessage: message,
                personaOverride: persona,
             turn: turn, work: work)
            let fromUser = Self.isUsersTurn(surface: surface, sessionId: projectionSessionId, dataRoot: dataRoot, turn: turn)
            var turn = turn
            if fromUser { UserTurnStamp.record(&turn, door: surface) }
            let cognitiveProjection = try await prepareCognitiveTurnProjection(
                surface: surface,
                userMessage: message,
                sessionId: projectionSessionId,
                fromUser: fromUser,
                history: { cares, _ in (await LivedMomentContext.reminders(in: context, among: cares), nil) },
                turn: turn)
            let contextWithCognition = await Self.contextByAppendingCognitiveCapsule(
                to: context,
                projection: cognitiveProjection?.projection
            )
            return (turn, contextWithCognition, cognitiveProjection)
        }
        var route: TurnRouteAdmission?
        if thoughtTurn.admission == nil {
            route = try await engine.router.checkedRoutingSnapshot().routeAdmission(
                for: surface, choice: thoughtTurn.providerChoice)
        }
        let (turn, projectedContext, pendingProjectionCommit) = if let route {
            try await withModelContext(route, turn: thoughtTurn) { turn in try await prepare(turn) }
        } else {
            try await prepare(thoughtTurn)
        }
        let call = LLMCall(turn: turn, surface: surface, purpose: purpose, session: runId)
        let requestTools = Set(projectedContext.toolSchemas.map(\.name))
        let gated = makeGatedToolDispatchClient(
            tools: tools, jobStore: engine.jobStore,
            fileAccess: fileAccess,
            approvalFiler: approvalFiler,
            dataRoot: dataRoot,
            verifiedSessionId: projectionSessionId,
            tracePeerTurn: true,
            work: work
        )
        let heard = Experience(id: runId, kind: .heard, cause: [parentID], evidence: [.init(source: "door", id: surface)],
                               face: Self.face(message, [], from: "self"), addressedTo: ["self"],
                               owes: ["answer": .init(to: "caller")], steeredBy: turn.steeringStamp())
        let began = ExperienceStore.record(dataRoot, runId,
            [.begin(heard), .append([.evidence(.init(source: "runtime", id: ExperienceStore.processID))], to: runId)])
        await began.value
        let observation = ToolLoopTraceObservation()
        let result: TurnEngineResult
        do {
            result = try await holding(turn.with(\.observation, observation)) { turn in
            try await holding(turn.with(\.execution, ChatTurnExecution())) { turn in
            try await holding(turn.with(\.peerSteering, turn.peerSteering ?? PeerDataTaint())) { turn in
            try await TurnTraceContext.$bus.withValue(turnTraceBus) {
            try await TurnTraceContext.$turnId.withValue(runId) {
            try await holding(turn.with(\.replyChoices, nil)) { turn in
            try await holding(turn.with(\.offeredTools, requestTools)) { turn in
                try await engine.executeTurnWithStreamingToolLoop(
                    surface: surface,
                    userMessage: message,
                    sessionId: nil,
                    toolSessionId: projectionSessionId,
                    runId: runId,
                    llm: llm,
                    tools: gated,
                    context: LazyContextBox(prepared: projectedContext),
                    onDelivery: { await self.commitDeliveredCognitiveTurnProjection(pendingProjectionCommit, turn: turn) },
                    providerAdmission: providerAdmission,
                    fileAccess: fileAccess,
                 turn: turn, work: work, call: call)
            }
            }
            }
            }
            }
            }
            }
        } catch {
            let failure = Self.ephemeralFailure(error, produced: nil, observation: observation)
            try await Self.settleEphemeralAnswer(runID: runId, output: failure.output,
                dispatches: observation.toolDispatches, state: failure.state, dataRoot: dataRoot, turn: turn)
            throw failure.error
        }
        let state = Task.isCancelled ? TurnEngineResult.TerminalState.stopped
            : result.resolvedTerminalReason(dataRoot: dataRoot).state
        let generatedAttachments = try await Self.settleEphemeralAnswer(runID: runId, output: result.reply,
            dispatches: result.toolDispatches, state: state, dataRoot: dataRoot, turn: turn)
        if state == .stopped {
            throw TurnEngineError.streamCancelled(partial: result.reply, underlying: CancellationError())
        }
        if result.completionState != .completed {
            throw EphemeralToolTurnIncomplete(
                output: result.reply,
                reason: "worker turn ended without a completed final reply; retained output is partial and attempted effects remain unverified"
            )
        }
        await result.afterReply?.start()
        let response = ChatResponse(
            runId: runId,
            model: result.modelUsed,
            reasoningEffort: projectedContext.reasoningEffort,
            output: result.reply,
            sessionId: nil,
            personaFingerprint: projectedContext.personaFingerprint,
            contextFingerprint: Self.contextFingerprint(recalledIds: result.recalledIds),
            attachments: generatedAttachments.isEmpty ? nil : generatedAttachments,
            providerCallCount: result.providerCallCount,
            terminalState: result.resolvedTerminalReason(dataRoot: dataRoot).state
        )
        if result.cognitiveContextDelivered, response.terminalState == .completed, !response.isSilentCompletion {
            await settle { [self] in await self.commitRepliedCognitiveTurnProjection(pendingProjectionCommit) }
        }
        return response
    }

    private static func ephemeralFailure(_ error: any Error, produced: TurnEngineResult?,
        observation: ToolLoopTraceObservation
    ) -> (output: String, state: TurnEngineResult.TerminalState, error: any Error) {
        let partial: String
        let underlying: any Error
        let stopped: Bool
        switch error {
        case TurnEngineError.streamCancelled(let text, let cause):
            partial = text; underlying = cause; stopped = true
        case TurnEngineError.streamInterrupted(let text, let cause):
            partial = text; underlying = cause; stopped = Task.isCancelled
        default:
            partial = (error as? EphemeralToolTurnIncomplete)?.output ?? observation.partialReply
            underlying = error; stopped = Task.isCancelled || error is CancellationError
        }
        let output = produced?.reply ?? partial
        let retained: any Error
        if stopped { retained = TurnEngineError.streamCancelled(partial: output, underlying: underlying) }
        else if let incomplete = error as? EphemeralToolTurnIncomplete { retained = incomplete }
        else { retained = TurnEngineError.streamInterrupted(partial: output, underlying: underlying) }
        return (output, stopped ? .stopped : .failed, retained)
    }

    @discardableResult
    private static func settleEphemeralAnswer(runID: String, output: String,
        dispatches: [TurnEngineResult.ToolDispatchRecord], state: TurnEngineResult.TerminalState, dataRoot: URL, turn: Turn
    ) async throws -> [MultimodalAttachment] {
        let attachments = ChatGeneratedImageArtifacts.attachments(from: dispatches, dataRoot: dataRoot)
        let answer = ChatResponse(runId: runID, model: "", output: output, attachments: attachments, terminalState: state)
        await settle {
            await recordAnswer(runID: runID, heardID: runID, evidence: nil, state: state,
                dataRoot: dataRoot, words: output, attachments: attachments, steeredBy: turn.steeringStamp(), silence: answer.isSilentCompletion ? runID : nil)
        }
        if answer.isSilentCompletion,
           try silentTurn(dataRoot: dataRoot, sessionId: nil, runId: runID, turnId: runID) == nil {
            throw ChatOrchestrationError.underlying("The turn's chosen silence could not be saved; repair its experience record.")
        }
        return attachments
    }

}
