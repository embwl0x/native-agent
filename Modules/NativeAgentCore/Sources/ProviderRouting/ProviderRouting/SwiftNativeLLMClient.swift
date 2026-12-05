import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `SwiftNativeLLMClient.swift` | Checked provider request admission, dispatch and lifecycle receipts |

public final class SwiftNativeLLMClient: LLMClient {
    private let router: SwiftNativeProviderRouting
    private let registry: ProviderRegistry
    private let diagnosticDataRoot: URL?
    private let lifecycleObserver: (any LLMCallLifecycleObserving)?
    /// Catalogs must use this body's exact root so a secondary runtime cannot consult the live user's cache.
    private let moonshotCatalogDataRoot: URL

    public init(
        router: SwiftNativeProviderRouting,
        registry: ProviderRegistry,
        diagnosticDataRoot: URL? = nil,
        lifecycleObserver: (any LLMCallLifecycleObserving)? = nil,
        moonshotCatalogDataRoot: URL = PersistenceCore.defaultDataRoot()
    ) {
        self.router = router
        self.registry = registry
        self.diagnosticDataRoot = diagnosticDataRoot
        self.lifecycleObserver = lifecycleObserver
        self.moonshotCatalogDataRoot = moonshotCatalogDataRoot
    }

    private static let firstPartyOAuthDirectProviderIDs: Set<String> = [
        "anthropic_oauth_direct",
        "openai_oauth_direct",
    ]

    private func validateCatalogAvailability(_ resolution: AdapterResolution) throws {
        if resolution.familyMismatch {
            throw LLMError.modelUnavailable(
                provider: resolution.providerId,
                model: resolution.model
            )
        }
        if Self.firstPartyOAuthDirectProviderIDs.contains(resolution.providerId), !resolution.catalogListsModel {
            throw LLMError.modelUnavailable(provider: resolution.providerId, model: resolution.model)
        }
        guard resolution.providerId == "openrouter" else { return }
        if OpenRouterModelCatalog.cachedAvailability(
            of: resolution.model,
            dataRoot: moonshotCatalogDataRoot
        ) == .unavailable {
            throw LLMError.modelUnavailable(
                provider: "openrouter",
                model: resolution.model
            )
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
        receipt: LLMCallTraceRecorder.Tally<LLMCallTraceRecorder.Receipt>? = nil,
        streamKind: LLMMessagesStreamKind? = nil,
        call: LLMCall
    ) async {
        guard !call.preview else { return }
        guard let terminal = started.terminal(
            phase, streamKind: streamKind?.rawValue,
            requestBytes: receipt?.withLock { $0.requestBytes }) else { return }
        await lifecycleObserver?.observeProviderCall(terminal)
        if phase == .succeeded {
            RepairOwed.settle(moonshotCatalogDataRoot, operation: "model.call:" + started.providerId + ":" + started.model,
                             evidence: .init(source: "provider", id: started.id))
        }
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

    /// Written under the request's identity: no row when the adapter's came first.
    private func recordFailedCall(_ started: LLMCallLifecycleEvent, error: Error,
                                  startedAt: TimeInterval, recorded: LLMCallTraceRecorder.Tally<LLMCallTraceRecorder.Receipt>, call: LLMCall) async -> Error {
        await LLMCallTraceRecorder.$requestRecorded.withValue(recorded) {
            await LLMCallTraceRecorder(dataRootOverride: diagnosticDataRoot).record(
                call: call, provider: started.providerId, model: started.model, streaming: started.streaming,
                usage: nil, ttftMs: nil,
                durationMs: Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000),
                status: "failed", errorDetail: ProviderFailure.diagnosticDescription(error))
        }
        if case .outputLengthLimit = error as? LLMError { return error }
        // This owns valid pipe prefixes and exact invalid bytes. A prose-only Diagnostic would discard the evidence needed to repair the encoding.
        if error is CodexOutputEncodingFailure { return error }
        if error is ProviderRecovery.Stopped { return error }
        if ProviderFailure.classify(error) == .contextTooLong { return ProviderFailure.normalize(error) }
        let detail = ProviderFailure.diagnosticDescription(error)
        let repair = ProviderFailure.repair(error, provider: started.providerId, model: started.model, surface: started.surface,
            dataRoot: moonshotCatalogDataRoot, id: "provider-repair:" + started.id, evidence: [.init(source: "provider", id: started.id)], call: call)
        let normalized = ProviderFailure.normalize(error) as? ProviderFailure.Diagnostic
        return ProviderFailure.Diagnostic(cause: ProviderFailure.classify(error) ?? .malformedResponse, detail: detail,
            deadlineExpired: normalized?.deadlineExpired ?? false, admitted: normalized?.admitted ?? false, repair: repair,
            tries: normalized?.tries ?? 1, retryAfter: normalized?.retryAfter)
    }

    private struct AdapterResolution: Sendable {
        let model: String
        let providerId: String
        let familyMismatch: Bool
        let catalogListsModel: Bool
    }

    private func resolveAdapter(_ admission: TurnRouteAdmission, call: LLMCall) throws -> AdapterResolution {
        let requestedProvider = admission.providerId
        guard let activeProvider = requestedProvider?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              ProviderToolCapability.transport(providerID: activeProvider) != nil else {
            throw LLMError.notConfigured(provider: requestedProvider.flatMap { $0.isEmpty ? nil : $0 } ?? "router")
        }
        let model: String
        let listsModel: Bool
        if FirstPartyModelDiscovery.isLiveRoute(activeProvider) {
            let list = FirstPartyModelDiscovery.currentList(route: activeProvider, dataRoot: moonshotCatalogDataRoot)
            model = list.isLive ? (list.row(for: admission.modelId)?.id ?? admission.modelId) : admission.modelId
            listsModel = list.models.contains { $0.id.caseInsensitiveCompare(model) == .orderedSame }
        } else {
            model = admission.modelId
            let catalog = SwiftNativeProviderRouting(dataRoot: moonshotCatalogDataRoot).catalogRows(activeProvider, preview: call.preview)
            listsModel = catalog.fault == nil && catalog.rows.contains {
                $0["id"]?.stringValue?.caseInsensitiveCompare(model) == .orderedSame
            }
        }
        let inferred = listsModel ? nil : SwiftNativeProviderRouting.inferredProviderID(forModel: model, dataRoot: moonshotCatalogDataRoot)
        let mismatch = inferred.map { !SwiftNativeProviderRouting.providerCanServeModel(activeProvider, inferredProvider: $0) } ?? false
        return AdapterResolution(model: model, providerId: activeProvider,
            familyMismatch: mismatch, catalogListsModel: listsModel)
    }

    public func servingProviderID(model: String?, call: LLMCall) async throws -> String {
        let admission = try await routeAdmission(model: model, call: call)
        let resolution = try resolveAdapter(admission, call: call)
        try validateCatalogAvailability(resolution)
        return resolution.providerId
    }

    package func reasoningCharacters(messages: [LLMMessage], system: String?, tools: [LLMToolSchema]?, model: String,
                                     provider: String?, call: LLMCall) async throws -> Int {
        guard let provider = provider?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let transport = registry.transports[provider] as? HTTPStreamTransport<ChatCompletionsWire>,
              let profile = transport.profile as? any ChatReasoningProfile,
              profile.extendsWholeRequest
                || messages.contains(where: { $0.role == .assistant && $0.content.contains { if case .toolUse = $0 { true } else { false } } })
        else { return 0 }
        var body: [String: Any] = [:]
        try OpenAITransport.applyTools(to: &body, tools: tools)
        let resolved = try resolveAdapter(await routeAdmission(model: model, call: call), call: call)
        let input = ProviderStreamInput(messages: messages, system: system, model: resolved.model, tools: tools, call: call)
        return try await ChatReasoningReplay(profile, body: &body, input: input).characters
    }

    public func requestOutputTokens(model: String, call: LLMCall) async throws -> Int {
        let admission = try await routeAdmission(model: model, call: call)
        let resolution = try resolveAdapter(admission, call: call)
        try validateCatalogAvailability(resolution)
        var routedCall = call
        routedCall.admission = try admission.modelAdmission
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
        if tools != nil, ProviderToolCapability.wire(providerID: resolution.providerId) == .textMarkers {
            let setting = "providers." + (ProviderSurfaceGroups.group(for: call.surface)
                ?? ProviderSurfaceGroups.chat).id + "_model"
            throw ToolFailureError(
                """
                    NativeAgent did not send this call: its dispatch bound a tools array to \(resolution.providerId) · \(resolution.model), whose \
                    transport takes tools as text markers. This is a fault in NativeAgent, not the provider; nothing was sent. \(setting) can move this \
                    work to another model meanwhile.
                    """,
                effects: .none, owner: "NativeAgent provider dispatch",
                nextCall: ToolFailureError.call("app", ["action": .string("setting.get"), "args": .object(["setting": .string(setting)])]))
        }
        return chosen
    }

    private func routeAdmission(model: String?, call: LLMCall) async throws -> TurnRouteAdmission {
        if let held = TurnRouteAdmission(heldBy: call, for: call.surface) { return held }
        let snapshot = try await checkedRoutingSnapshot(call: call)
        return try snapshot.routeAdmission(for: call.surface, suppliedModel: model ?? "", call: call)
    }

    private func checkedRoutingSnapshot(call: LLMCall) async throws -> ProviderRoutingSnapshot {
        do {
            return try await router.checkedRoutingSnapshot(preview: call.preview)
        }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch let failure as ToolFailureError {
            let id = "routing-repair:" + UUID().uuidString
            if !call.preview, let owner = failure.owner {
                RepairOwed.owe(router.dataRoot, id: id, kind: .act, operation: "provider.routing.read",
                    owner: owner, words: failure.message, nextCall: failure.nextCall, tap: failure.tap)
            }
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
                // A caller that brings its own sent-credential evidence (the connection check) records that verdict itself.
                let sent = call.sentCredential == nil ? SentCredential() : nil
                let attemptStartedAt = ProcessInfo.processInfo.systemUptime
                let requestBytes = LLMMessage.inputBytes(messages, system: system, tools: tools ?? [], toolResultContent: providerToolResultContent)
                let recorded = LLMCallTraceRecorder.Tally(LLMCallTraceRecorder.Receipt())
                recorded.withLock { $0.requestBytes = requestBytes }
                let front = Data(((system ?? "") + messages.flatMap(\.content).compactMap { block -> String? in
                    if case .text(let text) = block { return text }; return nil
                }.joined()).utf8)
                let prefixFingerprint = [front.prefix(2_000), front.prefix(8_000)]
                    .map(LLMCallTraceRecorder.fingerprint).joined(separator: ":")
                recorded.withLock {
                    $0.cacheScopeFingerprint = LLMCallTraceRecorder.fingerprint(Data((call.session ?? "").utf8))
                    $0.requestPrefixFingerprint = prefixFingerprint
                }
                do {
                    if !call.requestShapeUnmeasured, call.conversationRequest {
                        recorded.withLock {
                            $0.requestCharacters = LLMMessage.inputCharacters(messages, system: system, tools: tools ?? [],
                                toolResultContent: providerToolResultContent)
                            $0.requestPlan = call.requestPlan
                        }
                    }
                    let admission = try await self.routeAdmission(model: model, call: call)
                    if call.replyWork?.isStopped == true { throw CancellationError() }
                    var routedCall = call
                    routedCall.admission = try admission.modelAdmission
                    if routedCall.traceDataRoot == nil { routedCall.traceDataRoot = self.diagnosticDataRoot }
                    if let sent { routedCall.sentCredential = sent }
                    let held = routedCall
                    if let budget = held.turn?.tokenBudget, !budget.beginRequest() {
                        throw LLMError.outputLengthLimit(partial: budget.partialReply)
                    }
                    let resolution = try self.resolveAdapter(admission, call: call)
                    ProviderToolCapability.recordOfferedTools(providerID: resolution.providerId, tools: tools, call: held)
                    let started = await self.providerLifecycleStart(resolution: resolution, surface: held.surface,
                        streaming: true, reasoningEffort: admission.reasoningEffort, call: held)
                    lifecycle = started
                    try self.validateCatalogAvailability(resolution)
                    try await LLMCallTraceRecorder.$requestRecorded.withValue(recorded) {
                        let adapter = try self.adapter(for: resolution, tools: tools, call: held)
                        let kind = LLMMessagesStreamKind.incremental
                        streamKind = kind
                        try await LLMMessagesStreamKind.$current.withValue(kind) {
                            let stream = ProviderStreamGuard.wrap(makeUpstream: { wire in adapter.streamMessages(
                                messages: messages, system: system, model: resolution.model, tools: tools, call: wire) },
                                call: held)
                            try Task.checkCancellation()
                            held.lifetime.dispatched?()
                            for try await event in stream {
                                try Task.checkCancellation()
                                held.turn?.enclosingCall?.moved()
                                if let budget = held.turn?.tokenBudget {
                                    switch event {
                                    case .textDelta(let delta):
                                        let kept = budget.take(delta)
                                        if !kept.isEmpty { continuation.yield(.textDelta(kept)) }
                                    case .toolCall(let tool):
                                        _ = budget.take(tool.name + String(decoding: tool.inputJSON, as: UTF8.self), visible: false)
                                        if !budget.exhausted { continuation.yield(event) }
                                    case .keepAlive, .callInput, .replyTextSettled, .toolBoundary: continuation.yield(event)
                                    }
                                    if budget.exhausted { throw LLMError.outputLengthLimit(partial: budget.partialReply) }
                                } else { continuation.yield(event) }
                            }
                            try Task.checkCancellation()
                            if held.replyWork?.isStopped == true { throw CancellationError() }
                            await LLMCallTraceRecorder(dataRootOverride: self.diagnosticDataRoot).record(
                                call: held, provider: started.providerId, model: started.model, streaming: true,
                                usage: nil, ttftMs: nil, durationMs: Int((ProcessInfo.processInfo.systemUptime - attemptStartedAt) * 1000))
                        }
                    }
                    try Task.checkCancellation()
                    if held.replyWork?.isStopped == true { throw CancellationError() }
                    let answeredAt = Date()
                    await self.providerLifecycleFinish(started, phase: .succeeded, receipt: recorded,
                        streamKind: streamKind, call: held)
                    allowStopCancel()
                    await self.recordAnswer(sent, of: started, failure: nil, answeredAt: answeredAt, call: held)
                    continuation.finish()
                } catch is CancellationError {
                    if let lifecycle { await self.providerLifecycleFinish(lifecycle, phase: .cancelled, call: call) }
                    continuation.finish(throwing: CancellationError())
                } catch {
                    if let lifecycle {
                        let answeredAt = Date()
                        await self.providerLifecycleFinish(lifecycle, phase: .failed, receipt: recorded,
                            streamKind: streamKind, call: call)
                        let owned = await self.recordFailedCall(lifecycle, error: error,
                            startedAt: attemptStartedAt, recorded: recorded, call: call)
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
