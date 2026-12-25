import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import CoreGraphics
// Blueprint: | `MacControl.swift` | Mac control dispatch, admission, operation ownership and settlement |

public actor MacControl: MacControlClient {
    let now: @Sendable () -> Date
    let notificationCenterAdapter: (any NotificationPosting)?
    let appleScriptAdapter = AppleScriptExecution()
    let processAdapter = ProcessExecution()
    let fileManagerAdapter = FileBytes()
    let appControlAdapter = MacApplications()
    let openTargetAdapter = OpenTarget()
    private let suppliedAccessibilitySource: any MacAXElementSource
    func accessibilitySource(context: MacOperationContext) -> any MacAXElementSource { axSession(context: context)?.read ?? suppliedAccessibilitySource }
    let eventSink: any MacEventSink
    private let suppliedAccessibilityActSource: any MacAXActSource
    func accessibilityActSource(context: MacOperationContext) -> any MacAXActSource { axSession(context: context)?.act ?? suppliedAccessibilityActSource }
    struct AXSession: Sendable {
        let owner: ObjectIdentifier
        let read: any MacAXElementSource
        let act: any MacAXActSource
    }

    private func axSession(context: MacOperationContext) -> AXSession? {
        let owner = ObjectIdentifier(self)
        guard let session = context.axSession ?? context.capture?.axSession(for: owner),
              session.owner == owner else { return nil }
        return session
    }
    let effectObserverSource: any MacAXEffectObserverSource
    let screenCaptureSource: any MacScreenCaptureSource
    let pointerPositionSource = SystemMacPointerPositionSource()
    let screenImageRenderer: any MacScreenImageRenderer
    let screenViewStore: MacScreenViewStore
    let lookFrameStore: MacLookFrameStore
    let attentionEventSource: any MacAttentionEventSource
    let attentionStore: MacAttentionSessionStore
    let pasteboardSource: any MacPasteboardSource
    let policyProvider: (any MacControlPolicyProvider)?
    let auditDataRoot: URL?
    let operationStore: MacControlOperationStore?
    let permissionDataRoot: URL

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        notificationCenterAdapter: (any NotificationPosting)? = nil,
        accessibilitySource: any MacAXElementSource = defaultMacAXElementSource(),
        eventSink: any MacEventSink = defaultMacEventSink(),
        accessibilityActSource: any MacAXActSource = defaultMacAXActSource(),
        effectObserverSource: any MacAXEffectObserverSource = defaultMacAXEffectObserverSource(),
        screenCaptureSource: any MacScreenCaptureSource = defaultMacScreenCaptureSource(),
        screenImageRenderer: any MacScreenImageRenderer = defaultMacScreenImageRenderer(),
        screenViewStore: MacScreenViewStore = .shared,
        lookFrameStore: MacLookFrameStore = .shared,
        attentionEventSource: any MacAttentionEventSource = defaultMacAttentionEventSource(),
        attentionStore: MacAttentionSessionStore = .shared,
        pasteboardSource: any MacPasteboardSource = defaultMacPasteboardSource(),
        policyProvider: (any MacControlPolicyProvider)? = nil,
        auditDataRoot: URL? = nil,
        operationStore: MacControlOperationStore? = nil,
        permissionDataRoot: URL = defaultDataRoot()
    ) {
        self.now = now
        self.notificationCenterAdapter = notificationCenterAdapter
        self.suppliedAccessibilitySource = accessibilitySource
        self.eventSink = DriverCheckedMacEventSink(base: eventSink)
        self.suppliedAccessibilityActSource = accessibilityActSource
        self.effectObserverSource = effectObserverSource
        self.screenCaptureSource = screenCaptureSource
        self.screenImageRenderer = screenImageRenderer
        self.screenViewStore = screenViewStore
        self.lookFrameStore = lookFrameStore
        self.attentionEventSource = attentionEventSource
        self.attentionStore = attentionStore
        self.pasteboardSource = pasteboardSource
        self.policyProvider = policyProvider
        self.auditDataRoot = auditDataRoot
        self.operationStore = operationStore
        self.permissionDataRoot = permissionDataRoot
    }

    public func dispatch(action: String, body: [String: JSONValue], turn: Turn, context: MacOperationContext) async throws -> MacControlResult {
        if action == "attention", body["mode"] == .string("stop"),
           let session = body["session"]?.stringValue, !session.isEmpty {
            return await handleAttention(body, context: context)
        }
        return try await context.holding(\.looking, Self.isLooking(action: action, body: body) || action == "hand" && context.looking) { context in
            try await dispatchCore(action: action, body: body, capability: nil, turn: turn, context: context)
        }
    }

    public func dispatchApprovedInjection(
        action: String,
        body: [String: JSONValue],
        capability: MacInjectionCapability,
        turn: Turn, context: MacOperationContext
    ) async throws -> MacControlResult {
        try await context.holding(\.looking, Self.isLooking(action: action, body: body) || action == "hand" && context.looking) { context in
            try await dispatchCore(action: action, body: body, capability: capability, turn: turn, context: context)
        }
    }

    private static func isLooking(action: String, body: [String: JSONValue]) -> Bool {
        ["look", "view", "read", "menu", "focus_app", "open_target"].contains(action)
            || action == "act" && body["verb"]?.stringValue == "scroll"
            || action == "hand" && body["gesture"]?.stringValue == "scroll"
    }

    private func dispatchCore(
        action: String,
        body rawBody: [String: JSONValue],
        capability: MacInjectionCapability?,
        turn: Turn, context: MacOperationContext
    ) async throws -> MacControlResult {
        if context.axTargets == nil, let watch = context.life {
            let targets = MacAXTargets()
            _ = watch.attach(targets.life)
            return try await context.holding(\.axTargets, targets) { context in
                try await dispatchCore(action: action, body: rawBody, capability: capability, turn: turn, context: context)
            }
        }
        if axSession(context: context) == nil {
            let read: any MacAXElementSource = suppliedAccessibilitySource is SystemMacAXElementSource
                ? SystemMacAXElementSource() : suppliedAccessibilitySource
            let act: any MacAXActSource = suppliedAccessibilityActSource is SystemMacAXActSource
                ? SystemMacAXActSource() : suppliedAccessibilityActSource
            let created = AXSession(owner: ObjectIdentifier(self), read: read, act: act)
            let session = context.capture?.retainAXSession(created) ?? created
            return try await context.holding(\.axSession, session) { context in
                try await dispatchCore(action: action, body: rawBody, capability: capability, turn: turn, context: context)
            }
        }
        guard !context.expired else { return Self.deadlineResult(action: action) }
        try Task.checkCancellation()
        if context.dataRoot != permissionDataRoot {
            return try await context.holding(\.dataRoot, permissionDataRoot) { context in
                try await dispatchCore(action: action, body: rawBody, capability: capability, turn: turn, context: context)
            }
        }
        if context.observationMode == .passive {
            return try await dispatchBound(action: action, body: rawBody, capability: capability, turn: turn, context: context)
        }
        if context.driver == nil {
            let binding = try await attentionStore.bindDriver(eventSource: attentionEventSource)
            return try await withTaskCancellationHandler {
                defer { binding.releaseHeldInputs(); MacDriverBinding.retryOwedReleases() }
                return try await context.holding(\.driver, binding) { context in
                    try await dispatchCore(action: action, body: rawBody, capability: capability, turn: turn, context: context)
                }
            } onCancel: { binding.cancel() }
        }
        let normalized = action.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let background = normalized != "applescript"
            && (context.background || rawBody["background"] == .bool(true))
        return try await context.holding(\.background, background) { context in
            let counts = (requested: context.driver?.inputCount ?? 0, recovery: context.driver?.recoveryEventCount ?? 0)
            return try await context.with(\.actBegan, context.actBegan ?? ProcessInfo.processInfo.systemUptime)
                .with(\.session, context.session ?? turn.verifiedSessionID ?? turn.session)
                .holding(\.inputStartCounts, counts) { context in
                driverCheckedResult(try await dispatchBound(action: action, body: rawBody, capability: capability, turn: turn, context: context),
                    action: normalized, context: context)
            }
        }
    }

    static func accessibilityTouched(_ output: [String: JSONValue]) -> Bool {
        let outcomes = (output["ax_outcomes"]?.arrayValue ?? []).compactMap(\.objectValue) + [output]
        return output["focus_method"] == .string("ax_focus") || output["ax_delivered"] == .bool(true)
            || outcomes.contains { $0["ax_emission_attempted"] == .bool(true) || MacAXActOutcome.wasSent(.object($0)) }
    }

    private func driverCheckedResult(_ reply: MacControlResult, action: String, context: MacOperationContext) -> MacControlResult {
        if let refusal = context.driver?.takeAppActRefusal() {
            let result = refusal.result(action: action)
            guard action == "act", let output = reply.output.objectValue else { return result }
            return result.recording(output.filter { ["posted_events", "recovery_events_emitted"].contains($0.key) })
        }
        if let yield = context.driver?.takePersonYield(), macControlTakeoverActions.contains(action), context.driver?.yieldedToPerson != true {
            var output = reply.output.objectValue ?? [:]
            let emitted = max(0, (context.driver?.inputCount ?? 0) - context.inputStartCounts.requested)
            let accessibility = yield.afterRaise || Self.accessibilityTouched(output)
            let touched = emitted > 0 || accessibility
            var words = yield.words ?? ((yield.heldForeground ? "I held off bringing the app forward. " : "I stopped before the next input. ")
                + (emitted > 0 ? "Input from this act had already gone out." : "No input was sent.")
                + " " + yield.why)
            if accessibility { words += " An accessibility raise or focus from this act had already been performed." }
            output["status"] = .string("yielded_to_user")
            output["error"] = .string(Self.personActive)
            for key in ["guidance", "status_note", "diagnostic", "message"] { output[key] = .string(words) }
            output["verified"] = .bool(false)
            output["verification"] = .string("unverified")
            output["effects"] = .string(touched ? "unknown" : "none")
            output["effects_may_have_occurred"] = .bool(touched)
            return MacControlResult(ok: false, action: reply.action, output: .object(output), error: Self.personActive,
                durationMs: reply.durationMs, httpStatus: 409, operationId: reply.operationId,
                operationState: reply.operationState, verification: .unverified, nativePage: reply.nativePage)
        }
        guard macControlTakeoverActions.contains(action), context.driver?.yieldedToPerson == true else { return reply }
        var output: [String: JSONValue] = [:]
        if case .object(let existing) = reply.output { output = existing }
        output["status"] = .string("yielded_to_user")
        output["error"] = .string(MacAttentionSessionStore.driverRefusal(context: context))
        output["verification"] = .string("unverified")
        if action != "act" {
            let emitted = max(0, (context.driver?.inputCount ?? 0) - context.inputStartCounts.requested)
            output["posted_events"] = .int(Int64(emitted))
            if output["requested_events_emitted"] != nil { output["requested_events_emitted"] = .int(Int64(emitted)) }
        }
        return MacControlResult(
            ok: false, action: reply.action, output: .object(output),
            error: MacAttentionSessionStore.driverRefusal(context: context), durationMs: reply.durationMs,
            httpStatus: 409, operationId: reply.operationId,
            operationState: reply.operationState, verification: .unverified, nativePage: reply.nativePage
        )
    }

    private func dispatchBound(
        action: String,
        body rawBody: [String: JSONValue],
        capability: MacInjectionCapability?,
        turn: Turn, context: MacOperationContext
    ) async throws -> MacControlResult {
        let normalized = action.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !macControlDispatchableActions.contains(normalized) {
            throw MacControlError.unknownAction(normalized)
        }
        var body = rawBody
        body.removeValue(forKey: "__mac_injection_approved")
        if context.observationMode == .passive {
            return try await executeAction(normalized, body: body, turn: turn, context: context)
        }

        if let refusal = try await authorizeBoundInjection(normalized, body: body, capability: capability, turn: turn) {
            return refusal
        }

        if macControlLiveReadActions.contains(normalized) {
            return try await executeAction(normalized, body: body, turn: turn, context: context)
        }

        guard let operationStore else {
            return try await executeAction(normalized, body: body, turn: turn, context: context)
        }
        switch try await prepareStoredOperation(normalized, body: body, operationStore: operationStore, turn: turn, context: context) {
        case .finished(let result):
            return result
        case .accepted(let operationId, let executionKey, let operationBody, let outcome):
            let (startGate, task, execution) = registerStoredExecution(
                normalized, operationId: operationId, executionKey: executionKey, operationBody: operationBody,
                outcome: outcome, turn: turn, context: context
            )
            defer {
                task.cancel()
                startGate.resume(false)
            }
            return try await startStoredExecution(normalized, operationId: operationId, operationStore: operationStore,
                executionKey: executionKey, startGate: startGate, task: task, execution: execution, context: context)
        }
    }

    private func authorizeBoundInjection(
        _ normalized: String, body: [String: JSONValue], capability: MacInjectionCapability?, turn: Turn
    ) async throws -> MacControlResult? {
        if macControlAccessibilityInjectionActions.contains(normalized), let capability {
            if let failure = capability.authorizationFailure(
                action: normalized,
                body: body,
                now: now()
            ) {
                return await injectionApprovalRefusal(
                    action: normalized,
                    reason: "\(failure.rawValue): \(normalized) authorization did not match this call",
                    body: body, turn: turn
                )
            }
            guard await MacInjectionCapabilityLedger.shared.consume(
                nonce: capability.nonce,
                now: now()
            ) else {
                return await injectionApprovalRefusal(
                    action: normalized,
                    reason: "\(MacInjectionCapability.AuthorizationFailure.alreadyUsed.rawValue): "
                        + "\(normalized) authorization was already spent",
                    body: body, turn: turn
                )
            }
        } else if capability != nil {
            throw MacControlError.unknownAction(normalized)
        }
        return nil
    }

    private enum StoredOperationAdmission {
        case finished(MacControlResult)
        case accepted(String, MacControlInFlightRegistry.Key, [String: JSONValue], GatePreflightOutcome)
    }

    private func prepareStoredOperation(
        _ normalized: String, body: [String: JSONValue], operationStore: MacControlOperationStore,
        turn: Turn, context: MacOperationContext
    ) async throws -> StoredOperationAdmission {
        let operationId = body["operationId"]?.stringValue
            ?? body["operation_id"]?.stringValue
            ?? UUID().uuidString
        var operationBody = body
        operationBody["operationId"] = .string(operationId)
        let begin: MacControlOperationBeginOutcome
        do {
            let requestDigest = try MacControlOperationStore.requestDigest(
                action: normalized,
                body: operationBody
            )
            begin = try await operationStore.begin(
                operationId: operationId,
                action: normalized,
                requestDigest: requestDigest
            )
        } catch let error as ToolFailureError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MacControlError.operation(error.localizedDescription)
        }
        let executionKey: MacControlInFlightRegistry.Key
        switch begin {
        case .replay(let record):
            if let retained = MacControlInFlightRegistry.shared.execution(key: operationStore.executionKey(for: record))?.settledResult {
                return .finished(retained)
            }
            return .finished(Self.replayResult(record))
        case .duplicateActive(let record):
            if let retained = MacControlInFlightRegistry.shared.execution(key: operationStore.executionKey(for: record))?.settledResult {
                return .finished(retained)
            }
            return .finished(MacControlResult(
                ok: false,
                action: normalized,
                output: .object([
                    "status": .string("duplicate_active"),
                    "operationId": .string(operationId),
                ]),
                error: "operation already active",
                durationMs: 0,
                httpStatus: 409,
                operationId: operationId,
                operationState: record.state,
                verification: record.verification
            ))
        case .accepted(let record):
            guard let key = operationStore.executionKey(for: record) else { throw MacControlOperationStoreError.corruptStore }
            executionKey = key
        }

        let outcome: GatePreflightOutcome
        do { outcome = try await gatePreflightOutcome(action: normalized, body: operationBody, turn: turn, context: context) }
        catch {
            _ = try await settle {
                try await operationStore.transition(operationId: operationId, to: .cancelAcknowledged,
                    verification: .notRequired, outcomeCode: "cancelled_before_start",
                    admissionID: executionKey.admissionID, acknowledgePreStartCancellation: true)
            }
            throw error
        }
        if case .refuse(let refused) = outcome {
            let record = try await settle {
                try await operationStore.transition(operationId: operationId,
                    to: .refused, verification: .notRequired, expectedNextEvidence: nil, outcomeCode: "policy_refused",
                    admissionID: executionKey.admissionID,
                    acknowledgePreStartCancellation: true)
            }
            if record.state == .cancelAcknowledged {
                return .finished(Self.cancelledResult(action: normalized, record: record))
            }
            return .finished(Self.attachingOperation(refused, record: record))
        }
        return .accepted(operationId, executionKey, operationBody, outcome)
    }

    private func registerStoredExecution(
        _ normalized: String, operationId: String, executionKey: MacControlInFlightRegistry.Key,
        operationBody: [String: JSONValue], outcome: GatePreflightOutcome, turn: Turn, context: MacOperationContext
    ) -> (ContinuationOnce<Bool>, Task<MacControlResult, Error>, MacControlInFlightExecution) {
        let startGate = ContinuationOnce<Bool>()
        let task = Task<MacControlResult, Error> {
            guard await startGate.wait(budget: context.waitBudget, cancellingWith: false) else { throw context.cancellationError }
            try Task.checkCancellation()
            guard case .proceed(let fullMacAdmitted) = outcome else { preconditionFailure("Refused operations return before execution") }
            return try await turn.holding(\.fullMacAdmitted, fullMacAdmitted) { turn in
                try await context.holding(\.seesAsPerson, fullMacAdmitted) { context in
                    try await self.executeAction(normalized, body: operationBody, gateAlreadyChecked: true, turn: turn, context: context)
                }
            }
        }
        let execution = MacControlInFlightExecution(task: task)
        MacControlInFlightRegistry.shared.insert(execution, key: executionKey)
        Task {
            let bodyResult = (await task.result).map { self.driverCheckedResult($0, action: normalized, context: context) }
            let stopCause = execution.stopCause
            let settled: MacControlInFlightExecution.Settlement = await settle {
                do { return .init(response: try await self.finishKnownOperationResult(bodyResult,
                    action: normalized, operationId: operationId, admissionID: executionKey.admissionID, stopCause: stopCause), failure: nil) }
                catch { return .init(response: Self.settlementFailure(error, body: bodyResult,
                    action: normalized, operationId: operationId, context: context), failure: error) }
            }
            execution.finish(settled)
            MacControlInFlightRegistry.shared.finished(key: executionKey)
        }
        return (startGate, task, execution)
    }

    private func startStoredExecution(
        _ normalized: String, operationId: String, operationStore: MacControlOperationStore,
        executionKey: MacControlInFlightRegistry.Key,
        startGate: ContinuationOnce<Bool>, task: Task<MacControlResult, Error>, execution: MacControlInFlightExecution,
        context: MacOperationContext
    ) async throws -> MacControlResult {
        let started: MacControlOperationRecord
        do {
            started = try await settle {
                try await operationStore.transition(operationId: operationId,
                    to: .started, verification: .pending, expectedNextEvidence: "Mac Control terminal result",
                    admissionID: executionKey.admissionID, acknowledgePreStartCancellation: true)
            }
        } catch {
            task.cancel()
            startGate.resume(false)
            throw error
        }
        if started.state == .cancelAcknowledged {
            task.cancel()
            startGate.resume(false)
            return Self.cancelledResult(action: normalized, record: started)
        }
        let current: MacControlOperationRecord?
        do { current = try await operationStore.record(operationId: operationId, admissionID: executionKey.admissionID) }
        catch {
            task.cancel()
            startGate.resume(false)
            throw error
        }
        if Task.isCancelled || current?.state != .started {
            execution.requestCancellation(current?.state == .cancelRequested || !context.expired ? .cancelled : .deadline)
        }
        startGate.resume(true)
        await execution.wait(context: context)
        if let result = execution.settledResult { return result }
        guard let cause = execution.stopCause else { throw MacControlError.operation("Mac operation ended without a result or stop cause.") }
        let pending: Result<MacControlOperationRecord, Error> = await settle {
            do { return .success(try await operationStore.responseUnavailable(operationId: operationId,
                admissionID: executionKey.admissionID, cause: cause)) }
            catch { return .failure(error) }
        }
        if let result = execution.settledResult { return result }
        var response = Self.unknownResult(action: normalized, record: try pending.get())
        response.pendingExecutionKey = executionKey
        return response
    }

    public func cancel(operationId: String) async throws -> MacControlCancellationResult {
        guard let operationStore else {
            throw MacControlError.operation("""
                mac_operation_store_unconfigured: No operation store is configured. Repair NativeAgent's MacControl assembly before requesting cancellation; \
                inspect the affected app with mac.look for prior effects.
                """)
        }
        let pending: MacControlOperationRecord
        do {
            pending = try await operationStore.transition(
                operationId: operationId,
                to: .cancelRequested,
                verification: .pending,
                expectedNextEvidence: "Operation owner terminal settlement",
                outcomeCode: "cancel_requested"
            )
        } catch MacControlOperationStoreError.operationNotFound {
            throw MacControlError.operation("""
                mac_operation_not_found: No record exists for this operation_id. Check the original receipt's identity and inspect the affected app with \
                mac.look before further action.
                """)
        }
        if pending.state.isTerminal, pending.terminalAt != nil {
            return MacControlCancellationResult(
                operationId: operationId,
                state: pending.state,
                acknowledged: pending.state == .cancelAcknowledged
            )
        }
        let executionKey = operationStore.executionKey(for: pending)
        guard let execution = MacControlInFlightRegistry.shared.execution(key: executionKey) else {
            return MacControlCancellationResult(
                operationId: operationId,
                state: pending.state,
                acknowledged: false
            )
        }
        execution.requestCancellation()
        try await execution.waitForSettlement()
        guard let terminal = try await operationStore.record(operationId: operationId),
              operationStore.executionKey(for: terminal) == executionKey, terminal.state.isTerminal, terminal.terminalAt != nil else {
            throw MacControlError.operation("Cancellation settlement is not durably recorded for operation \(operationId); its outcome is unconfirmed.")
        }
        return MacControlCancellationResult(
            operationId: operationId,
            state: terminal.state,
            acknowledged: terminal.state == .cancelAcknowledged
        )
    }

    public func motorActionReadModel(actionId: String) async throws -> MotorActionReadModel? {
        try await operationStore?.motorActionReadModel(actionId: actionId)
    }

    struct WakeAttentionRefusal: Error {
        let result: MacControlResult
    }

    public func wakeScreenIfCovered(
        action: String,
        body: [String: JSONValue],
        turn: Turn, context: MacOperationContext
    ) async throws -> MacControlResult? {
        if context.observationMode == .passive {
            guard try MacScreenLock.isCovered() else { return nil }
            return MacControlResult(ok: false, action: action,
                output: .object(["status": .string("display_obstructed"),
                    "message": .string(MacScreenLock.passiveReply)]),
                error: "display_obstructed", durationMs: 0)
        }
        do {
            try await MacScreenLock.wakeIfCovered(turn: turn, context: context) {
                if let refusal = await self.attentionActionRefusal(action: action, body: body, turn: turn, context: context) {
                    throw WakeAttentionRefusal(result: refusal)
                }
            }
            let named = !(body["app"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
                || body["background"] == .bool(true)
            let behind = context.seat != nil || named && body["require_front"] != .bool(true)
            if !behind { try await PersonOnlyWindows.stepAsideForScreen(turn: turn) }
            return nil
        } catch let refusal as WakeAttentionRefusal {
            return refusal.result
        }
    }

    private func executeAction(
        _ normalized: String,
        body: [String: JSONValue],
        gateAlreadyChecked: Bool = false,
        turn: Turn, context: MacOperationContext
    ) async throws -> MacControlResult {
        if context.observationMode == .passive,
           !["look", "view", "read", "file/read", "spotlight", "clipboard_read"].contains(normalized) {
            return MacControlResult(ok: false, action: normalized,
                output: .object(["message": .string("raw view · passive observation · desktop effects are unavailable")]),
                error: "passive_observation", durationMs: 0)
        }
        if !gateAlreadyChecked {
            let outcome = try await gatePreflightOutcome(action: normalized, body: body, turn: turn, context: context)
            switch outcome {
            case .refuse(let result):
                return result
            case .proceed(let fullMacAdmitted):
                return try await turn.holding(\.fullMacAdmitted, fullMacAdmitted) { turn in
                    try await context.holding(\.seesAsPerson, fullMacAdmitted) { context in
                        try await executeAction(normalized, body: body, gateAlreadyChecked: true, turn: turn, context: context)
                    }
                }
            }
        }
        let takeoverStartedAt = macControlTakeoverActions.contains(normalized) ? ProcessInfo.processInfo.systemUptime : nil
        if takeoverStartedAt != nil,
           let refusal = await attentionActionRefusal(action: normalized, body: body, turn: turn, context: context) {
            return refusal
        }
        if context.observationMode == .passive,
           ["look", "view"].contains(normalized), try MacScreenLock.isCovered() {
            return MacControlResult(ok: false, action: normalized,
                output: .object(["status": .string("display_obstructed"), "message": .string(MacScreenLock.passiveReply)]),
                error: "display_obstructed", durationMs: 0)
        }
        if context.observationMode != .passive,
           ["look", "view", "act", "hand", "menu", "menu_press"].contains(normalized) || body["require_front"] == .bool(true) {
            let started = now()
            do {
                if let refusal = try await wakeScreenIfCovered(action: normalized, body: body, turn: turn, context: context) {
                    return refusal
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let covered = error as? MacScreenLock.Covered
                let code = covered?.code ?? "display_obstructed"
                let message = covered?.detail ?? error.localizedDescription
                return MacControlResult(
                    ok: false, action: normalized,
                    output: .object(["status": .string(code), "message": .string(message), "guidance": .string(message)]),
                    error: code, durationMs: Int(now().timeIntervalSince(started) * 1000)
                )
            }
        }
        switch normalized {
        case "notify":      return try await handleNotify(body)
        case "file/read":   return try await handleFileRead(body)
        case "file/write":  return try await handleFileWrite(body, phoneAppend: context.phoneWriteAppend)
        case "file/list":   return try await handleFileList(body)
        case "file/move":   return try await handleFileMove(body)
        case "file/trash":  return try await handleFileTrash(body)
        case "applescript": return try await handleAppleScript(body, context: context)
        case "volume":      return try await handleVolume(body)
        case "focus_app":   return try await handleFocusApp(body, turn: turn, context: context)
        case "quit_app":    return try await handleQuitApp(body, context: context)
        case "open_target": return try await handleOpenTarget(body, context: context)
        case "spotlight":   return try await handleSpotlight(body, reach: turn.reach)
        case "shell":       return try await handleShell(body)
        case "look":
            return await context.holding(\.readDeadline, min(Date().addingTimeInterval(MacAXLimits.readSeconds), context.wallDate ?? .distantFuture)) {
                context in await handleLook(body, turn: turn, context: context)
            }
        case "view":        return await handleView(body, context: context)
        case "attention":   return await handleAttention(body, context: context)
        case "keystroke":   return try await handleKeystroke(body, turn: turn, context: context)
        case "click":       return await handleClick(body, turn: turn, context: context)
        case "ax_act":      return await handleAXAct(body, turn: turn, context: context)
        case "act":         return await handleAct(body, turn: turn, context: context)
        case "hand":        return await handleHand(body, turn: turn, context: context)
        case "clipboard_read":  return handleClipboardRead(body)
        case "clipboard_write": return await handleClipboardWrite(body, context: context, startedAtUptime: takeoverStartedAt)
        case "menu":        return await handleMenu(body, context: context)
        case "menu_press":  return await handleMenuPress(body, turn: turn, context: context)
        case "read":        return await handleRead(body, turn: turn, context: context)
        default:
            throw MacControlError.unknownAction(normalized)
        }
    }
}
