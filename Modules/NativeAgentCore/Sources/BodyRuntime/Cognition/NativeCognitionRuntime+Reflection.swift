import Foundation
import NativeAgentShared
import SenseCore
import MindCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+Reflection.swift` | Retain reflection work and settle its receipts |


private enum CognitiveReflectionPersonaError: Error, Sendable, CustomStringConvertible {
    case compileFailed(String)
    case emptyCompiledPrompt(surface: String)

    var description: String {
        switch self {
        case .compileFailed(let detail):
            return "compileFailed(\(detail))"
        case .emptyCompiledPrompt(let surface):
            return "emptyCompiledPrompt(surface: \(surface))"
        }
    }
}

extension NativeCognitionRuntime {
    private static let reflectionCancelled = LoopTickOutcome.skipped(reason: "reflection cancelled")
    private static let reflectionCancelledBeforeDispatch = LoopTickOutcome.skipped(reason: "reflection cancelled before dispatch")

    public enum DreamReflection: Sendable { case judged(CognitiveReflectionReceipt), skipped(String) }

    public func produceDreamReflection(id: UUID, material: [String: CognitiveReflectionCause], epoch: UInt64) async throws -> DreamReflection {
        await bootstrap()
        try Task.checkCancellation()
        guard usesLiveAppBody, !isAdmissionClosed else {
            throw PersistenceCoreError.ioFailure("dream reflection awaits the running mind")
        }
        if let bootstrapFailure { throw PersistenceCoreError.ioFailure(bootstrapFailure) }
        guard await substrate.forgettingEpochs().mind == epoch else { throw CognitiveWriteDiscarded() }
        let reason = "dream:\(id.uuidString)"
        if let receipt = await substrate.reflectionReceiptSnapshot().first(where: {
            $0.request.reason == reason && !$0.cancelled && $0.judgment != nil
        }) {
            try await substrate.checkpointReflectionResultChecked(receipt)
            return .judged(receipt)
        }
        let configuration = await substrate.configurationSnapshot()
        guard configuration.enabled, configuration.reflectiveCallsEnabled else {
            return .skipped("reflection disabled")
        }
        guard configuration.persistenceEnabled else {
            throw PersistenceCoreError.ioFailure("dream reflection requires durable inner life")
        }
        var rem: [String: CognitiveReflectionCause] = [:]
        if let pending = replayReflectionMaterial, pending.epoch <= epoch {
            if pending.epoch == epoch { rem = pending.causes }
            replayReflectionMaterial = nil
        }
        defer { if !rem.isEmpty { retainReflectionMaterial((epoch, rem), replacingConflicts: false) } }
        let replay = await runEventDrivenReplay(reason: reason, material: nil)
        switch replay {
        case .completed: break
        case .skipped(_, _, .notNeeded): break
        case .skipped(let detail, _, _), .failed(let detail):
            throw PersistenceCoreError.ioFailure("dream reflection awaits replay: \(detail)")
        }
        let tickStart = ContinuousClock.now
        let outcome = await runReflectionIfDue(
            llm: NativeAgentEngine.makeSharedLLMClient(dataRoot: dataRoot, cognitionRuntime: self),
            reason: reason, material: material.merging(rem) { dream, _ in dream }, retainForDream: true, epoch: epoch)
        if case .skipped = outcome {} else { rem = [:] }
        await reportLoopOutcome(loopId: "cognition_reflection", outcome: outcome, since: tickStart)
        if let receipt = await substrate.reflectionReceiptSnapshot().first(where: {
            $0.request.reason == reason && !$0.cancelled && $0.judgment != nil
        }) {
            try await substrate.checkpointReflectionResultChecked(receipt)
            return .judged(receipt)
        }
        if outcome == Self.reflectionCancelled || outcome == Self.reflectionCancelledBeforeDispatch { throw CancellationError() }
        switch outcome {
        case .failed(let error): throw PersistenceCoreError.ioFailure("dream reflection failed: \(error)")
        case .skipped(let reason, _, .off): return .skipped(reason)
        case .skipped(let reason, _, .busy): throw DreamBusy(reason)
        case .skipped(let reason, _, let kind): throw PersistenceCoreError.ioFailure("dream reflection remains owed: \(kind.words(reason))")
        case .completed: throw PersistenceCoreError.ioFailure("dream reflection returned no judgment receipt")
        }
    }

    public func integrateDreamReflection(_ receipt: CognitiveReflectionReceipt, weight: Double) async throws -> String? {
        await bootstrap()
        if let bootstrapFailure { throw PersistenceCoreError.ioFailure(bootstrapFailure) }
        guard !isAdmissionClosed, await substrate.configurationSnapshot().persistenceEnabled else {
            throw PersistenceCoreError.ioFailure("dream reflection integration awaits saved inner life")
        }
        try await settle { [self] in try await substrate.persistReflectionResultChecked(receipt, weight: weight) }
        return await substrate.reflectionReceiptSnapshot().first { $0.id == receipt.id }?.integrationSkipped
    }

    func scheduleEventDrivenReflection(reason: String, material: ReplayReflectionMaterial) async {
        while let task = reflectionEventTask {
            await task.value
            guard !Task.isCancelled else { return }
        }
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        guard usesLiveAppBody else { return }
        reflectionEventTask = Task { [weak self] in
            await self?.runEventDrivenReflection(reason: reason, material: material)
        }
    }

    private func runEventDrivenReflection(reason: String, material: ReplayReflectionMaterial) async {
        defer { reflectionEventTask = nil }
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        let tickStart = ContinuousClock.now
        let outcome = await runReflectionIfDue(
            llm: NativeAgentEngine.makeSharedLLMClient(dataRoot: dataRoot, cognitionRuntime: self),
            reason: reason,
            material: material.causes, epoch: material.epoch
        )
        if case .skipped = outcome, await substrate.forgettingEpochs().mind == material.epoch {
            retainReflectionMaterial(material, replacingConflicts: false)
        }
        await reportLoopOutcome(loopId: "cognition_reflection", outcome: outcome, since: tickStart)
    }

    @discardableResult
    public func runReflectionIfDue(
        llm: any LLMClient,
        reason: String,
        material: [String: CognitiveReflectionCause]? = nil,
        retainForDream: Bool = false,
        epoch: UInt64? = nil
    ) async -> LoopTickOutcome {
        await bootstrap()
        if let bootstrapFailure { return Self.beatReflection(.failed(error: bootstrapFailure)) }
        if let providerRoutingFailure { return Self.beatReflection(.failed(error: providerRoutingFailure)) }
        let request: CognitiveReflectionRequest
        let lease = BackgroundWorkLease(dataRoot: dataRoot)
        let now = Date()
        let window = DeskDayWindow.key(now)
        let acquired = await lease.tryAcquire(holder: "reflection", window: window)
        if !acquired, Task.isCancelled { return Self.beatReflection(Self.reflectionCancelled) }
        if !acquired, !retainForDream {
            let held: (holder: String, acquiredAt: String)?
            do { held = try await lease.claim(window: window) }
            catch is CancellationError { return Self.beatReflection(Self.reflectionCancelled) }
            catch { return Self.beatReflection(.failed(error: "the background work lease could not be read: \(error.localizedDescription)")) }
            guard let held else {
                return Self.beatReflection(.failed(error: "the background work lease refused window \(window), but no claim on it was read"))
            }
            let opens = NativeTimestampFormat.plainZulu(DeskDayWindow.end(now))
            if held.holder == "reflection" {
                if let failed = failedReflection, failed.window == window {
                    return Self.beatReflection(.failed(error: "\(failed.error); this slot is spent, the next opens at \(opens)"))
                }
                return Self.beatReflection(.notNeeded("I already reflected in this two-hour slot, at \(held.acquiredAt); the next slot opens at \(opens)"))
            }
            return Self.beatReflection(.busy("\(held.holder) took this two-hour background slot at \(held.acquiredAt); the next slot opens at \(opens)"))
        }
        switch await substrate.planReflectionChecked(
            reason: reason,
            material: material, expectedEpoch: epoch
        ) {
        case .admitted(let planned):
            request = planned
        case .refused(let admission):
            if acquired { _ = await lease.releaseUnused(holder: "reflection", window: window) }
            switch admission.reason {
            case CognitiveSubstrate.reflectionRefusalDisabled: return Self.beatReflection(.off("reflection disabled"))
            case CognitiveSubstrate.reflectionRefusalCeilingReached, CognitiveSubstrate.reflectionRefusalInFlight:
                return Self.beatReflection(.busy(admission.detail))
            default: return Self.beatReflection(.failed(error: admission.detail))
            }
        }
        let reflectionOutcome = await executeReflection(request: request, llm: llm, retainForDream: retainForDream)
        if acquired, case .skipped = reflectionOutcome, reflectionOutcome != Self.reflectionCancelled {
            await settle { _ = await lease.releaseUnused(holder: "reflection", window: window) }
        }
        if case .failed(let error) = reflectionOutcome { failedReflection = (window, error) }
        publishRuntimeChange(reason: "reflection:finished")
        Self.beatReflection(reflectionOutcome)
        return reflectionOutcome
    }

    static let reflectionOrgan = "cognition_reflection"

    @discardableResult
    private static func beatReflection(_ outcome: LoopTickOutcome) -> LoopTickOutcome {
        OrganJudge.beat(reflectionOrgan, tick: outcome, cadence: nil)
        return outcome
    }

    @discardableResult
    public func runManualReflection(reason: String = "manual reflection") async -> LoopTickOutcome {
        await bootstrap()
        let configuration = await substrate.configurationSnapshot()
        guard configuration.enabled && configuration.reflectiveCallsEnabled else {
            let gateReason = "reflection is disabled"
            await substrate.recordReceipt(
                kind: "reflection.skipped",
                payload: .object([
                    "reason": .string(reason),
                    "status": .string("gate_denied"),
                    "error": .string(gateReason),
                ])
            )
            publishRuntimeChange(reason: "reflection:gate_denied")
            return .skipped(reason: gateReason)
        }
        if let providerRoutingFailure {
            await substrate.recordReceipt(
                kind: "reflection.skipped",
                payload: .object([
                    "reason": .string(reason),
                    "status": .string("provider_routing_unavailable"),
                    "error": .string(providerRoutingFailure),
                ])
            )
            publishRuntimeChange(reason: "reflection:provider_unavailable")
            return .skipped(reason: "provider routing unavailable: \(providerRoutingFailure)")
        }
        let request: CognitiveReflectionRequest
        switch await substrate.planReflectionChecked(reason: reason) {
        case .admitted(let planned):
            request = planned
        case .refused(let admission):
            await substrate.recordReceipt(
                kind: "reflection.skipped",
                payload: .object([
                    "reason": .string(reason),
                    "status": .string(admission.reason),
                    "detail": .string(admission.detail),
                ])
            )
            publishRuntimeChange(reason: "reflection:skipped")
            return .skipped(reason: admission.detail)
        }
        let outcome = await executeReflection(
            request: request,
            llm: NativeAgentEngine.makeSharedLLMClient(dataRoot: dataRoot, cognitionRuntime: self),
            retainForDream: false
        )
        publishRuntimeChange(reason: "reflection:manual_finished")
        return outcome
    }

    private func pendingPresentationChanges() async -> (storage: MemoryStorage, lines: [MemoryStorage.PresentationChange])? {
        do {
            let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
            let lines = try await storage.presentationChanges()
            return lines.isEmpty ? nil : (storage, lines)
        } catch {
            nativeLog("Could not read presentation changes for reflection: %@", error.localizedDescription)
            return nil
        }
    }

    @discardableResult
    private func executeReflection(
        request: CognitiveReflectionRequest,
        llm: any LLMClient,
        retainForDream: Bool
    ) async -> LoopTickOutcome {
        let result: CognitiveReflectionJudgment
        var plannedRequest = request
        let route: TurnRouteAdmission
        do {
            let snapshot = try await ProviderRouter(dataRoot: dataRoot)
                .checkedRoutingSnapshot()
            guard ProviderRoutingSurfaceLookup.value(snapshot.preferences, request.surface)?
                .model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                await substrate.releaseReflectionReservation(request: request)
                await substrate.recordReceipt(
                    kind: "reflection.model_unresolved",
                    payload: .object(["surface": .string(request.surface)])
                )
                return .skipped(reason: "No model is set up for Memory and mind yet.")
            }
            route = try snapshot.routeAdmission(for: request.surface, choice: nil, inheritChat: false)
            plannedRequest.model = route.modelId
            plannedRequest.provider = route.providerId ?? ""
            guard let effort = route.reasoningEffort else {
                throw ProviderRoutingError.configurationFailed("Reflection's admitted Think level is unavailable.")
            }
            plannedRequest.reasoningEffort = effort
        } catch is CancellationError {
            await substrate.releaseReflectionReservation(request: request)
            return Self.reflectionCancelledBeforeDispatch
        } catch {
            await substrate.releaseReflectionReservation(request: request)
            await substrate.recordReceipt(
                kind: "reflection.routing_unavailable",
                payload: .object([
                    "surface": .string(request.surface),
                    "error": .string(String(describing: error)),
                ])
            )
            return .skipped(reason: "The saved provider choice could not be read.")
        }
        let request = plannedRequest
        do {
            let system: String
            do { system = try await cognitiveReflectionSystemPrompt(surface: request.surface) }
            catch is CancellationError {
                await substrate.releaseReflectionReservation(request: request)
                return Self.reflectionCancelledBeforeDispatch
            }
            let admission = try route.modelAdmission
            let turn = Turn(dataRoot: dataRoot).with(\.envelope, TurnEnvelope.native("reflection", surface: request.surface))
                .with(\.admission, admission)
            var call = LLMCall(turn: turn, surface: request.surface, purpose: "reflection")
            call.session = nil
            let changes = await pendingPresentationChanges()
            let lines = changes?.lines.map(\.words) ?? []
            let raw = try await llm.complete(
                prompt: (lines + [request.prompt]).joined(separator: "\n"), system: system, model: nil,
                tools: nil, call: call)
            if let changes {
                await settle {
                    do { try await changes.storage.receivedPresentationChanges(changes.lines) }
                    catch { nativeLog("Could not acknowledge presentation changes: %@", error.localizedDescription) }
                }
            }
            result = try JSONValue.decodeCompletion(raw, as: CognitiveReflectionJudgment.self)
            try result.validate(material: request.material, cares: request.cares)
        } catch let error as CognitiveReflectionPersonaError {
            await substrate.recordReceipt(
                kind: "reflection.persona_load_failed",
                payload: .object([
                    "surface": .string(request.surface),
                    "error": .string(String(describing: error)),
                ])
            )
            if let failure = await settleReflectionResult(
                request: request,
                resultSummary: "reflection failed: persona load failed: \(String(describing: error))",
                rejection: "reflection persona failure was not accepted by the substrate",
                persistenceFailure: "reflection persona failure receipt persistence failed"
            ) { return failure }
            return .failed(error: "reflection persona load failed: \(error.localizedDescription)")
        } catch is CancellationError {
            if let failure = await settleReflectionResult(
                request: request,
                resultSummary: "reflection cancelled",
                cancelled: true,
                rejection: "reflection cancellation was not accepted by the substrate",
                persistenceFailure: "reflection cancellation receipt persistence failed"
            ) { return failure }
            return Self.reflectionCancelled
        } catch {
            if let failure = await settleReflectionResult(
                request: request,
                resultSummary: "reflection failed: \(String(describing: error))",
                rejection: "reflection failure was not accepted by the substrate",
                persistenceFailure: "reflection failure receipt persistence failed"
            ) { return failure }
            return .failed(error: "reflection failed: \(error.localizedDescription)")
        }

        if let failure = await settleReflectionResult(
            request: request,
            resultSummary: result.reflection,
            judgment: result,
            retainForDream: retainForDream,
            rejection: "reflection result was not accepted by the substrate",
            persistenceFailure: "reflection judgment or effect settlement remains owed"
        ) { return failure }
        let persistenceEnabled = await substrate.configurationSnapshot().persistenceEnabled
        return .completed(result: persistenceEnabled
            ? "reflection result and receipt are durable"
            : "reflection result integrated in memory-only mode")
    }

    private func settleReflectionResult(
        request: CognitiveReflectionRequest,
        resultSummary: String,
        judgment: CognitiveReflectionJudgment? = nil,
        cancelled: Bool = false,
        retainForDream: Bool = false,
        rejection: String,
        persistenceFailure: String
    ) async -> LoopTickOutcome? {
        await settle { [self] in
            await self.persistReflectionSettlement(request: request, resultSummary: resultSummary,
                judgment: judgment, cancelled: cancelled, retainForDream: retainForDream,
                rejection: rejection, persistenceFailure: persistenceFailure)
        }
    }

    private func persistReflectionSettlement(
        request: CognitiveReflectionRequest, resultSummary: String,
        judgment: CognitiveReflectionJudgment?, cancelled: Bool, retainForDream: Bool,
        rejection: String, persistenceFailure: String
    ) async -> LoopTickOutcome? {
        defer { scheduleDirtyMicrocycle(reason: "reflection_result") }
        guard let receipt = await substrate.recordReflectionResult(
            request: request,
            resultSummary: resultSummary,
            provider: request.provider,
            cancelled: cancelled,
            judgment: judgment,
            journalPending: retainForDream
        ) else { return .failed(error: rejection) }
        do {
            try await substrate.checkpointReflectionResultChecked(receipt)
            if !retainForDream { try await substrate.persistReflectionResultChecked(receipt) }
        } catch {
            return .failed(error: "\(persistenceFailure): \(error.localizedDescription)")
        }
        return nil
    }

    private func cognitiveReflectionSystemPrompt(surface: String) async throws -> String {
        let persona = cognitionPersonaEngine()
        let packet: PersonalityPacket
        do {
            let userMemoryCore = try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot)
                ? try await MemoryStore.userCoreForBackground(dataRoot: dataRoot)
                : nil
            let held = SelfInMind.texts(try await MemoryStore.selfStorage(dataRoot: dataRoot).selfInMind())
            packet = try await PersonaCompiler(engine: persona).compile(
                surface: surface, userMemoryCore: userMemoryCore, held: held
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CognitiveReflectionPersonaError.compileFailed(String(describing: error))
        }
        let compiled = packet.compiledSystemPrompt
        guard !compiled.isEmpty else {
            throw CognitiveReflectionPersonaError.emptyCompiledPrompt(surface: surface)
        }
        await substrate.recordReceipt(
            kind: "reflection.persona_context",
            payload: .object([
                "surface": .string(packet.surface),
                "personaId": .string(packet.personaId),
                "personaKind": .string(packet.personaKind),
                "fingerprint": .string(packet.fingerprint),
                "docCount": .int(Int64(packet.activeDocs.count)),
            ])
        )
        let boundary = try completionPolicy("reflection", section: "system")
        return [compiled, boundary].joined(separator: "\n\n")
    }

    private func cognitionPersonaEngine() -> PersonaEngine {
        usesLiveAppBody
            ? PersonaEngine(dataRoot: dataRoot)
            : PersonaEngine.isolated(dataRoot: dataRoot)
    }

    public func reflectionRouteStatus() async -> NativeReflectionRouteStatus {
        do {
            let router = ProviderRouter(dataRoot: dataRoot)
            let inventory = try await router.checkedProviderSnapshot()
            let snapshot = inventory.routing
            let surface = "cognition_reflection"
            let routeRefusal = snapshot.unusablePickNotice(for: surface)
            guard let preference = ProviderRoutingSurfaceLookup.value(snapshot.preferences, surface),
                  !preference.model.isEmpty || routeRefusal != nil else {
                return NativeReflectionRouteStatus(
                    model: "",
                    providerReady: false,
                    modelAdmitted: false,
                    detail: "No reflection route is configured."
                )
            }
            guard let providerID = ProviderRoutingSurfaceLookup.value(snapshot.activeProviders, surface),
                  let provider = inventory.providers.first(where: { $0.id == providerID }) else {
                return NativeReflectionRouteStatus(
                    model: preference.model,
                    providerReady: false,
                    modelAdmitted: false,
                    detail: "The selected reflection provider is unavailable."
                )
            }
            guard provider.configured == true else {
                return NativeReflectionRouteStatus(
                    model: preference.model,
                    providerReady: false,
                    modelAdmitted: false,
                    detail: provider.lastError ?? "Connect \(provider.displayName ?? providerID) before reflection can run."
                )
            }
            do {
                let route = try snapshot.routeAdmission(for: surface, inheritChat: false)
                var call = LLMCall(turn: nil, surface: surface, purpose: "reflection")
                call.admission = try route.modelAdmission
                let llm = NativeAgentEngine.makeSharedLLMClient(dataRoot: dataRoot, cognitionRuntime: self)
                _ = try await llm.servingProviderID(model: nil, call: call)
                return NativeReflectionRouteStatus(
                    model: route.modelId, providerReady: true, modelAdmitted: true, detail: "Reflection route is ready.",
                    modelName: provider.modelCatalog?.arrayValue?.compactMap(\.objectValue)
                        .first { $0["id"] == .string(route.modelId) }?["name"]?.stringValue
                )
            } catch {
                return NativeReflectionRouteStatus(
                    model: preference.model, providerReady: true, modelAdmitted: false, detail: routeRefusal ?? error.localizedDescription
                )
            }
        } catch {
            return NativeReflectionRouteStatus(
                model: "",
                providerReady: false,
                modelAdmitted: false,
                detail: "Reflection routing is unavailable: \(error.localizedDescription)"
            )
        }
    }

}
