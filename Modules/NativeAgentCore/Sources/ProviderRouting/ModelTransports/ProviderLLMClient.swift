import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ProviderLLMClient.swift` | Checked provider request admission, dispatch and lifecycle receipts; a request waits here behind its account's hold and is asked again when it ends |

public final class ProviderLLMClient: LLMClient {
    private let router: ProviderRouter
    private let registry: ProviderRegistry
    private let diagnosticDataRoot: URL?
    private let lifecycleObserver: (any LLMCallLifecycleObserving)?
    private let modelCallObserver: TurnPresentationModelCall.Observer?
    private let moonshotCatalogDataRoot: URL

    public init(
        router: ProviderRouter,
        registry: ProviderRegistry,
        diagnosticDataRoot: URL? = nil,
        lifecycleObserver: (any LLMCallLifecycleObserving)? = nil,
        moonshotCatalogDataRoot: URL = PersistenceCore.defaultDataRoot(),
        modelCallObserver: TurnPresentationModelCall.Observer? = nil
    ) {
        self.router = router
        self.registry = registry
        self.diagnosticDataRoot = diagnosticDataRoot
        self.lifecycleObserver = lifecycleObserver
        self.moonshotCatalogDataRoot = moonshotCatalogDataRoot
        self.modelCallObserver = modelCallObserver
    }

    private static let firstPartyOAuthDirectProviderIDs: Set<String> = [
        "anthropic_oauth_direct",
        "openai_oauth_direct",
    ]

    private func validateCatalogAvailability(_ resolution: AdapterResolution) throws {
        if resolution.familyMismatch || (Self.firstPartyOAuthDirectProviderIDs.contains(resolution.providerId) && !resolution.catalogListsModel) {
            throw LLMError.modelUnavailable(provider: resolution.providerId, model: resolution.model)
        }
    }

    private func providerLifecycleStart(
        resolution: AdapterResolution,
        surface: String,
        streaming: Bool,
        reasoningEffort: String?, call: LLMCall
    ) async -> LLMCallLifecycleEvent {
        let event = LLMCallLifecycleEvent(
            id: UUID().uuidString.lowercased(),
            phase: .started,
            providerId: resolution.providerId,
            model: resolution.model,
            surface: surface,
            sessionId: call.session,
            turnId: call.turn?.id,
            reasoningEffort: reasoningEffort,
            streaming: streaming
        )
        if !call.preview { await lifecycleObserver?.observeProviderCall(event) }
        return event
    }

    private func providerLifecycleFinish(
        _ started: LLMCallLifecycleEvent,
        phase: LLMCallLifecyclePhase,
        streamKind: LLMMessagesStreamKind? = nil,
        call: LLMCall
    ) async {
        guard !call.preview else { return }
        guard let terminal = started.terminal(phase, streamKind: streamKind?.rawValue) else { return }
        await lifecycleObserver?.observeProviderCall(terminal)
    }

    private func recordAnswer(
        _ sent: SentCredential?,
        of started: LLMCallLifecycleEvent,
        failure: Error?,
        answeredAt: Date,
        call: LLMCall
    ) async {
        guard !call.preview, let credential = sent?.fingerprint else { return }
        let answer: LLMProviderStatusFeed.Answer
        if let failure {
            guard ProviderFailure.classify(failure) == .authExpired else { return }
            answer = .rejected(ProviderFailure.diagnosticDescription(failure))
        } else { answer = .answered }
        await LLMProviderStatusFeed.recordAnswer(
            answer, providerID: started.providerId, model: started.model,
            credential: credential, dataRoot: router.dataRoot, answeredAt: answeredAt
        )
    }

    private func explainFailedCall(_ started: LLMCallLifecycleEvent, error: Error, call: LLMCall) -> Error {
        if case .outputLengthLimit = error as? LLMError { return error }
        if error is CodexOutputEncodingFailure { return error }
        if ProviderFailure.classify(error) == .contextTooLong { return ProviderFailure.normalize(error) }
        let detail = ProviderFailure.diagnosticDescription(error)
        let repair = ProviderFailure.repair(error, provider: started.providerId, model: started.model, surface: call.modelSurface)
        let normalized = ProviderFailure.normalize(error) as? ProviderFailure.Diagnostic
        return ProviderFailure.Diagnostic(cause: ProviderFailure.classify(error) ?? .malformedResponse, detail: detail,
            deadlineExpired: normalized?.deadlineExpired ?? false, admitted: normalized?.admitted ?? false, repair: repair,
            tries: normalized?.tries ?? 1, retryAfter: normalized?.retryAfter)
    }

    private struct AdapterResolution: Sendable {
        let model: String
        let providerId: String
        let modelDisplayName: String
        let familyMismatch: Bool
        let catalogListsModel: Bool
    }

    private func providerID(for admission: TurnRouteAdmission) throws -> String {
        let requestedProvider = admission.providerId
        guard let activeProvider = requestedProvider?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              ProviderToolCapability.transport(providerID: activeProvider) != nil else {
            throw LLMError.notConfigured(provider: requestedProvider.flatMap { $0.isEmpty ? nil : $0 } ?? "router")
        }
        return activeProvider
    }

    private func resolveAdapter(_ admission: TurnRouteAdmission, call: LLMCall) throws -> AdapterResolution {
        let activeProvider = try providerID(for: admission)
        let model: String
        let listedModel: Bool
        let modelName: String?
        if FirstPartyModelDiscovery.isLiveRoute(activeProvider) {
            let list = FirstPartyModelDiscovery.currentList(route: activeProvider, dataRoot: moonshotCatalogDataRoot)
            let requested = activeProvider == "deepseek" ? FirstPartyModelCatalog.deepSeekModelID(admission.modelId) : admission.modelId
            model = list.isLive ? (list.row(for: requested)?.id ?? requested) : requested
            let row = list.models.first { $0.id.caseInsensitiveCompare(model) == .orderedSame }
            listedModel = row != nil
            modelName = row?.name
        } else {
            model = admission.modelId
            let catalog = ProviderRouter(dataRoot: moonshotCatalogDataRoot).catalogRows(activeProvider, preview: call.preview)
            let row = ProviderRouter.listed(model, provider: activeProvider, in: catalog.rows)
            listedModel = catalog.fault == nil && row != nil
            modelName = row?.name
        }
        let inferred = listedModel ? nil : ProviderRouter.inferredProviderID(forModel: model, dataRoot: moonshotCatalogDataRoot)
        let mismatch = inferred.map { !ProviderRouter.providerCanServeModel(activeProvider, inferredProvider: $0) } ?? false
        return AdapterResolution(model: model, providerId: activeProvider, modelDisplayName: modelName ?? model,
            familyMismatch: mismatch, catalogListsModel: listedModel)
    }

    private func attemptPresentation(
        _ resolution: AdapterResolution, call: LLMCall
    ) -> ProviderStreamGuard.PresentAttempt? {
        guard !call.preview, let reply = call.replyPresentation, let turn = call.turn,
              let presentation = turn[TurnPresentationModelCall.InFlight.self], let modelCallObserver else { return nil }
        let model = switch reply {
        case .conversation: resolution.modelDisplayName
        case .helper: call.admission?.model ?? resolution.model
        }
        return { id, started in
            if started { presentation.start(.init(id: id, model: model)) }
            else { presentation.end(id) }
            modelCallObserver(turn)
        }
    }

    public func servingProviderID(model: String?, call: LLMCall) async throws -> String {
        let admission = try await routeAdmission(model: model, call: call)
        return try providerID(for: admission)
    }

    public func openConnection(call: LLMCall) async {
        guard let provider = try? await servingProviderID(model: nil, call: call) else { return }
        await registry.transports[provider]?.openConnection()
    }

    public func requestOutputTokens(model: String, call: LLMCall) async throws -> Int {
        let admission = try await routeAdmission(model: model, call: call)
        let resolution = try resolveAdapter(admission, call: call)
        var routedCall = call
        if call.admission == nil { routedCall.admission = try admission.modelAdmission }
        return try adapter(for: resolution, tools: nil, call: routedCall)
            .requestOutputTokens(model: resolution.model, call: routedCall)
    }

    private func adapter(
        for resolution: AdapterResolution,
        tools: [LLMToolSchema]?,
        call: LLMCall
    ) throws -> any LLMTransport {
        guard let chosen = registry.transports[resolution.providerId] else {
            throw LLMError.notConfigured(provider: resolution.providerId)
        }
        if tools != nil, call.admission?.capabilities?.toolWire == .textMarkers {
            throw ToolFailureError("I couldn’t send native tools to \(resolution.model). This model takes calls as text.", effects: .none)
        }
        return chosen
    }

    private func routeAdmission(model: String?, call: LLMCall) async throws -> TurnRouteAdmission {
        if let held = TurnRouteAdmission(heldBy: call, for: call.modelSurface) { return held }
        let snapshot = try await checkedRoutingSnapshot(call: call)
        return try snapshot.routeAdmission(for: call.modelSurface, suppliedModel: model ?? "", call: call)
    }

    private func requireStanding(_ admission: TurnRouteAdmission, model: String?, call: LLMCall) async throws {
        let now: ModelAdmission
        if let route = call.asker?.route {
            guard let read = try? await route() else { return }
            now = read
        } else {
            guard call.admission == nil, let read = try? await routeAdmission(model: model, call: call).modelAdmission else { return }
            now = read
        }
        guard now.provider != admission.providerId || now.model != admission.modelId else { return }
        throw ProviderHold.Moved(admission: now)
    }

    private func checkedRoutingSnapshot(call: LLMCall) async throws -> ProviderRoutingSnapshot {
        do {
            return try await router.checkedRoutingSnapshot(preview: call.preview)
        }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch let failure as ToolFailureError {
            throw ProviderFailure.Diagnostic(cause: .routingUnavailable, detail: failure.message, repair: failure)
        }
        catch {
            throw ProviderFailure.Diagnostic(cause: .routingUnavailable,
                detail: "\(router.dataRoot.appendingPathComponent("providers").path): \(ProviderFailure.diagnosticDescription(error))")
        }
    }

    public func complete(
        prompt: String, system: String?, model: String?, tools: [LLMToolSchema]?, call: LLMCall
    ) async throws -> String {
        try await LLMMessageStreamEvent.reply(
            collecting: { held in self.streamMessages(messages: [.user(prompt)], system: system,
                model: model, tools: tools, call: held) },
            using: LLMCallTraceRecorder(dataRootOverride: diagnosticDataRoot), call: call)
    }

    private struct StreamStopTarget: Sendable {
        var task: Task<Void, Never>?
        var cancellable = false
        var stopped = false
        var finished = false
    }

    public func streamMessages(
        messages: [LLMMessage], system: String?, model: String?, tools: [LLMToolSchema]?, call: LLMCall
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let stopTarget = LLMCallTraceRecorder.Tally(StreamStopTarget())
            let allowStopCancel: @Sendable () -> Void = {
                stopTarget.withLock { state -> Task<Void, Never>? in
                    state.cancellable = true
                    return state.stopped ? state.task : nil
                }?.cancel()
            }
            let task = Task {
                defer {
                    stopTarget.withLock {
                        $0.finished = true
                        $0.task = nil
                    }
                }
                var lifecycle: LLMCallLifecycleEvent?
                var streamKind: LLMMessagesStreamKind?
                let sent = call.sentCredential == nil ? SentCredential() : nil
                let recorded = LLMCallTraceRecorder.Tally(LLMCallTraceRecorder.Receipt())
                let recovery = call.providerRecovery ?? ProviderRecovery()
                let holds = ProviderHolds.at(self.router.dataRoot), seat = holds.enter(call.asker)
                defer { holds.leave(seat) }
                do {
                    let measure = call.conversationRequest && !call.requestShapeUnmeasured
                    if measure {
                        let characters = call.measured?.characters ?? LLMMessage.inputCharacters(messages, system: system, tools: tools ?? [],
                            toolResultContent: providerToolResultContent)
                        recorded.withLock {
                            $0.requestCharacters = characters
                            $0.recordsSessionUsage = call.recordsSessionUsage
                        }
                    }
                    recovery.held(false)
                    asking: while true {
                        let admission = try await self.routeAdmission(model: model, call: call)
                        if call.replyWork?.isStopped == true { throw CancellationError() }
                        var routedCall = call
                        if call.admission == nil { routedCall.admission = try admission.modelAdmission }
                        if routedCall.traceDataRoot == nil { routedCall.traceDataRoot = self.diagnosticDataRoot }
                        if let sent { routedCall.sentCredential = sent }
                        routedCall.providerRecovery = recovery
                        let held = routedCall
                        let asked = try self.resolveAdapter(admission, call: call)
                        let admit: @Sendable (AdapterResolution) async throws -> Void = { route in
                            if recovery.once || call.preview {
                                return holds.asks(seat, provider: route.providerId, model: route.model)
                            }
                            try await holds.pass(seat, provider: route.providerId, model: route.model, call: held) {
                                try await self.requireStanding(admission, model: model, call: call)
                            }
                        }
                        do { try await admit(asked) }
                        catch is ProviderHold.Moved where call.admission == nil { continue asking }
                        let resolution = asked.catalogListsModel ? asked : try self.resolveAdapter(admission, call: call)
                        if measure {
                            let pictures = call.measured?.pictureTokens ?? LLMMessage.pictureTokens(messages, model: resolution.model)
                            recorded.withLock { $0.pictureTokens = pictures }
                        }
                        let started = await self.providerLifecycleStart(resolution: resolution, surface: held.surface,
                            streaming: true, reasoningEffort: admission.reasoningEffort, call: held)
                        lifecycle = started
                        streamKind = nil
                        var produced = false
                        do {
                            try self.validateCatalogAvailability(resolution)
                            let adapter = try self.adapter(for: resolution, tools: tools, call: held)
                            let kind = LLMMessagesStreamKind.incremental
                            streamKind = kind
                            try await LLMMessagesStreamKind.$current.withValue(kind) {
                                let stream = ProviderStreamGuard.wrap(providerId: resolution.providerId, model: resolution.model,
                                    request: recorded.withLock { $0 }, call: held, requiresNetworkPath: adapter.requiresNetworkPath,
                                    readmit: { try await admit(resolution) },
                                    presentAttempt: self.attemptPresentation(resolution, call: held)) { wire in
                                    var wireMessages = messages
                                    if wire.asker != nil, let note = wire.turn?[HeldNote.self]?.current { wireMessages.appendUserText(note) }
                                    return adapter.streamMessages(messages: wireMessages, system: system, model: resolution.model, tools: tools, call: wire)
                                }
                                try Task.checkCancellation()
                                held.lifetime.dispatched?()
                                for try await event in stream {
                                    try Task.checkCancellation()
                                    held.turn?.enclosingCall?.moved()
                                    if !produced, event.producesOutput {
                                        produced = true
                                        holds.answered(seat, provider: resolution.providerId, model: resolution.model)
                                    }
                                    continuation.yield(event)
                                }
                            }
                        } catch let moved as ProviderHold.Moved {
                            await self.providerLifecycleFinish(started, phase: .cancelled, streamKind: streamKind, call: held)
                            lifecycle = nil
                            if call.admission == nil { continue asking }
                            throw moved
                        } catch {
                            if streamKind == nil {
                                await LLMCallTraceRecorder().recordEnd(call: held, provider: resolution.providerId, model: resolution.model,
                                    receipt: recorded, error: error)
                            }
                            if !recovery.once, !call.preview, !Task.isCancelled, call.replyWork?.isStopped != true, let cause = ProviderHold.cause(error) {
                                await self.providerLifecycleFinish(started, phase: .failed, streamKind: streamKind, call: held)
                                await self.recordAnswer(sent, of: started, failure: error, answeredAt: Date(), call: held)
                                holds.refused(seat, provider: resolution.providerId, model: resolution.model, cause: cause,
                                    retryAfter: ProviderFailure.retryDelay(after: error))
                                lifecycle = nil
                                if !produced { continue asking }
                                recovery.held(true)
                            }
                            throw error
                        }
                        try Task.checkCancellation()
                        if held.replyWork?.isStopped == true { throw CancellationError() }
                        if !produced { holds.answered(seat, provider: resolution.providerId, model: resolution.model) }
                        let answeredAt = Date()
                        await self.providerLifecycleFinish(started, phase: .succeeded,
                            streamKind: streamKind, call: held)
                        allowStopCancel()
                        await self.recordAnswer(sent, of: started, failure: nil, answeredAt: answeredAt, call: held)
                        break asking
                    }
                    continuation.finish()
                } catch let error as TurnTokenBudget.Spent {
                    if let lifecycle {
                        await self.providerLifecycleFinish(lifecycle, phase: .failed, streamKind: streamKind, call: call)
                    }
                    continuation.finish(throwing: error)
                } catch let moved as ProviderHold.Moved {
                    continuation.finish(throwing: moved)
                } catch is CancellationError {
                    if let lifecycle { await self.providerLifecycleFinish(lifecycle, phase: .cancelled, call: call) }
                    continuation.finish(throwing: CancellationError())
                } catch {
                    if let lifecycle {
                        let answeredAt = Date()
                        await self.providerLifecycleFinish(lifecycle, phase: .failed,
                            streamKind: streamKind, call: call)
                        let owned = self.explainFailedCall(lifecycle, error: error, call: call)
                        allowStopCancel()
                        await self.recordAnswer(sent, of: lifecycle, failure: error, answeredAt: answeredAt, call: call)
                        continuation.finish(throwing: owned)
                        return
                    }
                    continuation.finish(throwing: ProviderFailure.normalize(error))
                }
            }
            stopTarget.withLock { state -> Task<Void, Never>? in
                guard !state.finished else { return nil }
                state.task = task
                return state.cancellable && state.stopped ? task : nil
            }?.cancel()
            call.replyWork?.own(task, stop: {
                stopTarget.withLock { state -> Task<Void, Never>? in
                    state.stopped = true
                    return state.cancellable ? state.task : nil
                }?.cancel()
            })
            continuation.onTermination = { _ in task.cancel() }
        }
    }

}
