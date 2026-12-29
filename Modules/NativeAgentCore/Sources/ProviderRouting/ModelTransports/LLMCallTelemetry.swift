import Synchronization
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import os
// Blueprint: | `LLMCallTelemetry.swift` | One trace per upstream attempt, with provider usage for spend and run accounting and opening against opening and subsequent attempts against their own turn (`firstDifference`), handed on as the route's session receipt when the call is a conversation's |

public final class LLMCallTraceRecorder: Sendable {
    public struct SessionUsageDidChange: NotificationCenter.MainActorMessage {
        public typealias Subject = NSString
        public let sessionID: String
        public init(sessionID: String) { self.sessionID = sessionID }
    }

    public final class Tally<Value: Sendable>: Sendable {
        private let value: Mutex<Value>
        public init(_ value: Value) { self.value = Mutex(value) }
        public func withLock<Result: Sendable>(_ body: (inout Value) -> Result) -> Result {
            value.withLock { body(&$0) }
        }
    }

    @TaskLocal public static var requestRecorded: Tally<Receipt>?
    public struct Spend: Sendable {
        public var knownTokens = 0
        public var complete = true
        public var total: Int? { complete ? knownTokens : nil }
        public init() {}
    }
    enum SpendPart: LLMCallPart { static let unset: Tally<Spend>? = nil }
    package enum MemoryHead: LLMCallPart { package static let unset = false }

    package struct CachedPrefix: Sendable, LLMCallPart {
        package static let unset: Tally<CachedPrefix?>? = nil
        package let provider, model: String
        package let uncached: Int
        package let charactersPerToken: Double
        package let shortWrite: Bool
        let startedAt: ContinuousClock.Instant

        package var expired: Bool { shortWrite && ContinuousClock.now - startedAt >= .seconds(300) }
    }

    public struct Receipt: Sendable {
        fileprivate var publish: (@Sendable (Error?) async -> Void)?
        var startedAt = ContinuousClock.now
        var wireUsage = LLMUsage()
        var requestID: String?
        var plan: PlanUse?
        var charge: [String: JSONValue] = [:]
        var wire: WireBody.Receipt?
        public var requestCharacters: Int?
        var reasoningHeld = ReasoningTally()
        var reasoningSent = ReasoningTally()
        var sentCharacters: Int? { requestCharacters.map { $0 - reasoningHeld.characters + reasoningSent.characters } }
        var pictureTokens: Int?
        var recordsSessionUsage = false
        public init() {}
    }

    private static let lastSent = Mutex<[String: (at: Date, wire: WireBody.Receipt)]>([:])

    private static func compare(_ wire: WireBody.Receipt?, call: LLMCall, provider: String, model: String,
                                payload: inout [String: JSONValue]) {
        let conversation = call[ConversationWire.self]
        if let conversation {
            let prior = conversation.attempt.withLock { held in
                let before = held
                held = (true, wire)
                return before
            }
            if prior.started {
                payload["prefixBaseline"] = .string("previousAttempt")
                if let last = prior.wire { payload["firstDifference"] = wire?.parting(from: last) }
                return
            }
        }
        guard let scope = call.cacheScope ?? call.session else { return }
        let group = conversation == nil ? "purpose:" + call.purpose : "opening"
        let key = [call.traceDataRoot?.path ?? "", scope, group, provider, model].joined(separator: "\u{1F}")
        let last = lastSent.withLock { held in
            let last = held[key]?.wire
            held[key] = wire.map { (Date(), $0) }
            if held.count > 64, let oldest = held.min(by: { $0.value.at < $1.value.at })?.key { held[oldest] = nil }
            return last
        }
        payload["prefixBaseline"] = .string(conversation == nil ? "samePurpose" : "previousOpening")
        if let last { payload["firstDifference"] = wire?.parting(from: last) }
    }

    static func recordReasoningHeld(in messages: [LLMMessage]) {
        requestRecorded?.withLock {
            $0.reasoningHeld = ReasoningTally(in: messages)
            $0.reasoningSent = ReasoningTally()
        }
    }

    static func recordReasoningSent(_ sent: ReasoningTally) {
        requestRecorded?.withLock { $0.reasoningSent = sent }
    }

    static func captureUsage(_ usage: LLMUsage) {
        requestRecorded?.withLock { $0.wireUsage.merge(usage) }
    }

    static func captureCharge(_ usage: [String: Any]) {
        var fields: [String: JSONValue] = [:]
        fields["cost"] = PlanUse.amount(usage["cost"]).map(JSONValue.string)
        fields["is_byok"] = PlanUse.flag(usage["is_byok"]).map(JSONValue.bool)
        if let details = usage["cost_details"] as? [String: Any] {
            for key in ["upstream_inference_cost", "upstream_inference_prompt_cost", "upstream_inference_completions_cost"] {
                fields[key] = PlanUse.amount(details[key]).map(JSONValue.string)
            }
        }
        if !fields.isEmpty { requestRecorded?.withLock { $0.charge.merge(fields) { _, latest in latest } } }
    }

    private let dataRootOverride: URL?

    public init(dataRootOverride: URL? = nil) {
        self.dataRootOverride = dataRootOverride
    }

    func diagnosticDataRoot(call: LLMCall) -> URL {
        call.traceDataRoot ?? dataRootOverride ?? PersistenceCore.defaultDataRoot()
    }

    func recordEnd(call: LLMCall, provider: String, model: String, receipt: Tally<Receipt>, error: Error?) async {
        guard !call.preview else { return }
        await Self.$requestRecorded.withValue(receipt) {
            if let publish = receipt.withLock({ $0.publish.take() }) {
                await publish(error)
            } else {
                let (usage, start) = receipt.withLock { ($0.wireUsage, $0.startedAt) }
                await publish(call: call, provider: provider, model: model, streaming: true, usage: usage.isEmpty ? nil : usage, ttftMs: nil,
                    durationMs: Int((ContinuousClock.now - start) / .milliseconds(1)), terminalError: error)
            }
        }
    }

    public func record(
        call: LLMCall,
        replayCharacters: Int = 0,
        provider: String,
        model: String,
        streaming: Bool,
        usage: LLMUsage?,
        ttftMs: Int?,
        durationMs: Int,
        status: String = "ok",
        substitutedFrom: String? = nil,
        cacheMarkers: [LLMCacheMarker]? = nil,
        stopReason: String? = nil,
        errorDetail: String? = nil
    ) async {
        guard !call.preview else { return }
        let publish: @Sendable (Error?) async -> Void = { error in
            await self.publish(call: call, replayCharacters: replayCharacters, provider: provider,
                model: model, streaming: streaming, usage: usage, ttftMs: ttftMs, durationMs: durationMs, decoderStatus: status,
                substitutedFrom: substitutedFrom, cacheMarkers: cacheMarkers, stopReason: stopReason, errorDetail: errorDetail, terminalError: error)
        }
        if let receipt = Self.requestRecorded {
            receipt.withLock {
                if $0.publish == nil { $0.publish = publish }
            }
        } else { await publish(nil) }
    }

    private func publish(
        call: LLMCall, replayCharacters: Int = 0, provider: String, model: String, streaming: Bool,
        usage: LLMUsage?, ttftMs: Int?, durationMs: Int, decoderStatus: String? = nil, substitutedFrom: String? = nil,
        cacheMarkers: [LLMCacheMarker]? = nil, stopReason: String? = nil, errorDetail: String? = nil, terminalError: Error?
    ) async {
        let cancelled = terminalError is CancellationError
        let status = if cancelled { "cancelled" }
            else if terminalError != nil, decoderStatus == nil || decoderStatus == "ok" { "failed" }
            else { decoderStatus ?? "ok" }
        let requestShapeUnmeasured = call.requestShapeUnmeasured || (terminalError != nil && decoderStatus == nil)
        let terminalDetail = terminalError.map(ProviderFailure.diagnosticDescription)
        let measuredInput = usage?.logicalInputTokens()
        let usageComplete = measuredInput != nil && usage?.outputTokens != nil
        let accountingOverflow = Self.account(call, measuredInput: measuredInput, measuredOutput: usage?.outputTokens)
        let purpose = call.purpose
        let routedSurface = call.surface
        let surface: String = {
            switch purpose {
            case "memory_interpret", "memory_held", "kind_backfill": return "memory"
            case "digest", "probe": return purpose
            default: return routedSurface
            }
        }()
        let turnId = call.turn?.id ?? "unknown"
        let recordedAt = Date()
        let recordedAtISO = NativeTimestampFormat.plainZulu(recordedAt)
        let receiptOrder = Int64(recordedAt.timeIntervalSince1970 * 1_000_000)
        var payload: [String: JSONValue] = [
            "provider": .string(provider),
            "model": .string(model),
            "surface": .string(surface),
            "purpose": .string(purpose),
            "streaming": .bool(streaming),
            "durationMs": .int(Int64(durationMs)),
            "status": .string(status),
            "turnId": .string(turnId),
        ]
        if call[MemoryHead.self] { payload["memoryHeadOnly"] = .bool(true) }
        if let ttftMs { payload["ttftMs"] = .int(Int64(ttftMs)) }
        if accountingOverflow { payload["tokenAccountingOverflow"] = .bool(true) }
        payload["tokenAccounting"] = .string(usageComplete && !accountingOverflow ? "complete" : "unavailable")
        let (request, requestCharacters) = describeRequest(call: call, provider: provider, model: model,
            replayCharacters: replayCharacters, payload: &payload)
        let prefix = requestShapeUnmeasured ? nil : await call.prefixMeasurement?.resolved()
        if let prefix {
            for (key, value) in prefix.payload { payload[key] = value }
        } else if requestShapeUnmeasured {
            payload["requestShape"] = .string("unmeasured")
        }
        if let substitutedFrom, !substitutedFrom.isEmpty, substitutedFrom != model {
            payload["substitutedFrom"] = .string(substitutedFrom)
        }
        if let cacheMarkers {
            payload["cacheMarkerCount"] = .int(Int64(cacheMarkers.count))
            payload["cacheMarkers"] = .array(cacheMarkers.map(\.json))
        }
        if !requestShapeUnmeasured,
           let weight = call.prefixMeasurement?.toolWeight {
            payload["tools.floorSchemaBytes"] = .int(Int64(weight.floorBytes))
            payload["tools.appendedSchemaBytes"] = .int(Int64(weight.appendedBytes))
            payload["tools.wireSchemaBytes"] = .int(Int64(weight.wireBytes))
        }
        if let wire = request?.wire, let prefix { payload.merge(wire.payload(prefix: prefix)) { _, actual in actual } }
        if let stopReason { payload["stopReason"] = .string(stopReason) }
        let detail = cancelled ? terminalDetail : errorDetail.trimmedNonEmpty ?? terminalDetail
        if let errorDetail = detail.trimmedNonEmpty {
            payload["error"] = .string(String(ContextSecretContentPolicy.redactedFragment(errorDetail).prefix(4096)))
        } else if status == "failed" {
            let reason = stopReason.trimmedNonEmpty.map { "stopped with " + $0 } ?? "failed without reporting a reason"
            payload["error"] = .string(String(ContextSecretContentPolicy.redactedFragment("\(provider) \(model) \(reason).").prefix(4096)))
        }
        if let tally = call[CachedPrefix.self], status == "ok", !requestShapeUnmeasured, !accountingOverflow,
           call.turn?[HeldNote.self]?.current == nil, let request, request.wire != nil,
           let usage, let input = measuredInput, let read = usage.cacheReadInputTokens, read <= input,
           let requestCharacters, requestCharacters > 0, let pictures = request.pictureTokens, pictures >= 0, pictures < input,
           request.reasoningHeld.count == request.reasoningSent.count, replayCharacters == 0 {
            let shortWrite = usage.additiveInputCounters && cacheMarkers?.contains {
                $0.ttl == "5m" && $0.position.hasPrefix("messages[")
            } == true
            let created = shortWrite ? usage.cacheCreationInputTokens ?? 0 : 0
            if read + created > 0 {
                let prefix = CachedPrefix(provider: provider, model: model, uncached: input - read - created,
                    charactersPerToken: Double(requestCharacters) / Double(input - pictures), shortWrite: shortWrite, startedAt: request.startedAt)
                tally.withLock { $0 = prefix }
            }
        }
        if let usage { Self.addUsage(usage, to: &payload) }
        let id = UUID().uuidString.lowercased()
        var row = TurnTraceEvent(
            kind: "llm.call", title: model, status: status, payload: .object(payload), id: id, createdAt: recordedAtISO,
            turnId: call.turn?.id, sessionId: call.session, surface: surface, turn: call.turn
        )
        row.planReading = request?.plan?.detail(answered: status == "ok")
        let usageReceipt = sessionReceipt(call: call, status: status, request: request, requestCharacters: requestCharacters,
            usage: usage, turnId: turnId, surface: surface, provider: provider, model: model, recordedAtISO: recordedAtISO,
            receiptOrder: receiptOrder, prefix: prefix)
        await write(row, id: id, usageReceipt: usageReceipt, call: call)
    }

    private static func account(_ call: LLMCall, measuredInput: Int?, measuredOutput: Int?) -> Bool {
        guard let spent = call.spent else { return false }
        return spent.withLock { total in
            guard let input = measuredInput, let output = measuredOutput, output >= 0 else {
                total.complete = false
                return false
            }
            let (tokens, callOverflow) = input.addingReportingOverflow(output)
            let (sum, aggregateOverflow) = total.knownTokens.addingReportingOverflow(tokens)
            let overflow = callOverflow || aggregateOverflow
            if overflow { total.complete = false }
            else { total.knownTokens = sum }
            return overflow
        }
    }

    private func describeRequest(call: LLMCall, provider: String, model: String, replayCharacters: Int,
                                 payload: inout [String: JSONValue]) -> (Receipt?, Int?) {
        if provider == "openrouter", let cost = Self.requestRecorded?.withLock({ $0.charge["cost"]?.stringValue }) {
            var reading = PlanUse.Reading(request: Self.requestRecorded?.withLock { $0.requestID })
            reading.put("charge", .detail("Call cost · \(cost) credits"))
            _ = PlanUse.heard(reading.fields, root: diagnosticDataRoot(call: call))
        }
        let request = Self.requestRecorded?.withLock { $0 }
        if let id = request?.requestID { payload["request"] = .string(id) }
        if let charge = request?.charge, !charge.isEmpty { payload["openRouterCredits"] = .object(charge) }
        if let wire = request?.wire { payload["requestBytes"] = .int(Int64(wire.bytes)) }
        Self.compare(request?.wire, call: call, provider: provider, model: model, payload: &payload)
        let requestCharacters = (request?.sentCharacters).map { $0 + replayCharacters }
        if let requestCharacters { payload["requestCharacters"] = .int(Int64(requestCharacters)) }
        if let pictures = request?.pictureTokens, pictures > 0 { payload["pictureTokens"] = .int(Int64(pictures)) }
        if let request, request.reasoningHeld.count > 0 {
            payload["reasoningItemsSent"] = .int(Int64(request.reasoningSent.count))
            payload["reasoningItemsLeftOut"] = .int(Int64(request.reasoningHeld.count - request.reasoningSent.count))
        }
        if let streamKind = LLMMessagesStreamKind.current {
            payload["streamKind"] = .string(streamKind.rawValue)
        }
        return (request, requestCharacters)
    }

    private static func addUsage(_ usage: LLMUsage, to payload: inout [String: JSONValue]) {
        payload["additiveInputCounters"] = .bool(usage.additiveInputCounters)
        if let v = usage.inputTokens { payload["inputTokens"] = .int(Int64(v)) }
        if let v = usage.outputTokens { payload["outputTokens"] = .int(Int64(v)) }
        if let v = usage.reasoningOutputTokens { payload["reasoningOutputTokens"] = .int(Int64(v)) }
        if let v = usage.cacheReadInputTokens {
            payload["cacheReadInputTokens"] = .int(Int64(v))
        }
        if let v = usage.cacheCreationInputTokens {
            payload["cacheCreationInputTokens"] = .int(Int64(v))
        }
        if let v = usage.cacheWriteInputTokens { payload["cacheWriteInputTokens"] = .int(Int64(v)) }
        if let v = usage.cacheWrite30mInputTokens { payload["cacheWrite30mInputTokens"] = .int(Int64(v)) }
        if let v = usage.cacheWrite12hInputTokens { payload["cacheWrite12hInputTokens"] = .int(Int64(v)) }
        if let v = usage.cacheWrite5mInputTokens { payload["cacheWrite5mInputTokens"] = .int(Int64(v)) }
        if let v = usage.cacheWrite1hInputTokens { payload["cacheWrite1hInputTokens"] = .int(Int64(v)) }
    }

    private func sessionReceipt(call: LLMCall, status: String, request: Receipt?, requestCharacters: Int?,
                                usage: LLMUsage?, turnId: String, surface: String, provider: String, model: String,
                                recordedAtISO: String, receiptOrder: Int64, prefix: ConversationPrefixTelemetrySnapshot?) -> SessionUsageReceiptWrite? {
        guard status == "ok",
              !call.requestShapeUnmeasured,
              request?.recordsSessionUsage == true,
              let requestCharacters,
              let usage,
              let logicalInputTokens = usage.logicalInputTokens(),
              let rawSessionID = call.session,
              let sessionID = NativeAgentChatSessionID.normalizedPathComponent(rawSessionID) else {
            return nil
        }
        let root = diagnosticDataRoot(call: call)
        let path = Self.sessionUsagePath(sessionId: sessionID, dataRoot: root)
        var value: [String: JSONValue] = [
            "schema": .string(Self.sessionUsageSchema),
            "sessionId": .string(sessionID),
            "turnId": .string(turnId),
            "surface": .string(surface),
            "provider": .string(provider),
            "model": .string(model),
            "additiveInputCounters": .bool(usage.additiveInputCounters),
            "lastRequestInputTokens": .int(Int64(logicalInputTokens)),
            "requestCharacters": .int(Int64(requestCharacters)),
            "pictureTokens": .int(Int64(request?.pictureTokens ?? 0)),
            "recordedAt": .string(recordedAtISO),
            "recordedAtEpochMicros": .int(receiptOrder),
        ]
        if let prefix { value["historyContextWindow"] = .string(prefix.historyContextWindow) }
        if let count = usage.inputTokens {
            value["reportedInputTokens"] = .int(Int64(max(0, count)))
        }
        if let count = usage.cacheReadInputTokens {
            value["cacheReadInputTokens"] = .int(Int64(max(0, count)))
        }
        if let count = usage.cacheCreationInputTokens {
            value["cacheCreationInputTokens"] = .int(Int64(max(0, count)))
        }
        if let count = usage.cacheWriteInputTokens { value["cacheWriteInputTokens"] = .int(Int64(max(0, count))) }
        if let count = usage.cacheWrite30mInputTokens { value["cacheWrite30mInputTokens"] = .int(Int64(max(0, count))) }
        if let count = usage.cacheWrite12hInputTokens { value["cacheWrite12hInputTokens"] = .int(Int64(max(0, count))) }
        return SessionUsageReceiptWrite(
            path: path,
            sessionId: sessionID,
            value: value
        )
    }

    func recordPartialReply(output: String, error: Error, call: LLMCall) async {
        guard !call.preview else { return }
        let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
        var payload: [String: JSONValue] = ["purpose": .string(call.purpose),
            "outputBytes": .int(Int64(output.utf8.count)), "cancelled": .bool(cancelled)]
        if ProviderFailure.classify(error) == .refused {
            payload["outcome"] = .string("refused")
        } else {
            payload["output"] = .string(TurnTraceRedactor.redactText(output))
            payload["error"] = .string(ProviderFailure.diagnosticDescription(error))
        }
        let row = TurnTraceEvent(
            kind: "llm.reply.partial", title: "Incomplete model reply",
            status: cancelled ? "cancelled" : "failed",
            payload: .object(payload), createdAt: NativeTimestampFormat.plainZulu(Date()),
            turnId: call.turn?.id, sessionId: call.session, surface: call.surface, turn: call.turn
        )
        let root = diagnosticDataRoot(call: call)
        await settle { await TurnTracePersistLane(dataRootOverride: root).append(row) }
    }

    private static let pendingUsageReceipts = WorkDrain()

    public static func joinPendingUsageReceipts() async {
        await pendingUsageReceipts.drain()
    }

    private func write(_ row: TurnTraceEvent, id: String,
                       usageReceipt: SessionUsageReceiptWrite?, call: LLMCall) async {
        let root = call.traceDataRoot ?? dataRootOverride
        let bus = call.turn.flatMap { _ in TurnTraceContext.bus ?? (root == nil ? TurnTraceBus.shared : nil) }
        await settle {
            do {
                if let bus { try await bus.deliverOnce(row, transitionId: id) }
                else { try await TurnTracePersistLane(dataRootOverride: root).appendChecked(row, durable: true) }
            } catch {
                ModuleLog(category: "LLMCallTraceRecorder")("llm.call settlement failed (\(id), turn \(row.turnId)): \(error)", level: .error)
            }
        }
        if let usageReceipt {
            if root != nil { await settle { await SessionUsageReceiptWriter.shared.write(usageReceipt) } }
            else {
                Self.pendingUsageReceipts.launch(priority: .utility) {
                    await SessionUsageReceiptWriter.shared.write(usageReceipt)
                }
            }
        }
    }

}

extension LLMCall {
    public var spent: LLMCallTraceRecorder.Tally<LLMCallTraceRecorder.Spend>? {
        get { self[LLMCallTraceRecorder.SpendPart.self] }
        set { self[LLMCallTraceRecorder.SpendPart.self] = newValue }
    }
}
