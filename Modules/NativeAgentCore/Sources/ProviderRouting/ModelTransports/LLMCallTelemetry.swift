import Synchronization
import CryptoKit
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import os
// Blueprint: | `LLMCallTelemetry.swift` | One trace per upstream attempt, with provider usage for spend, run accounting and eligible session receipts |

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
    package enum CacheReadPart: LLMCallPart { package static let unset: Tally<Int?>? = nil }

    public struct Receipt: Sendable {
        fileprivate var publish: (@Sendable (Error?) async -> Void)?
        var wireUsage = LLMUsage()
        public var requestBytes: Int?
        public var requestFront: String? {
            guard let cacheScopeFingerprint, let requestPrefixFingerprint else { return nil }
            return "\(cacheScopeFingerprint):\(requestPrefixFingerprint)"
        }
        var cacheScopeFingerprint: String?
        var requestPrefixFingerprint: String?
        public var requestCharacters: Int?
        var recordsSessionUsage = false
        public init() {}
    }

    static func fingerprint(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    static func recordCacheScope(_ scope: String?) {
        requestRecorded?.withLock { $0.cacheScopeFingerprint = fingerprint(Data((scope ?? "").utf8)) }
    }

    static func captureUsage(_ usage: LLMUsage) {
        requestRecorded?.withLock { $0.wireUsage.merge(usage) }
    }

    private let dataRootOverride: URL?

    public init(dataRootOverride: URL? = nil) {
        self.dataRootOverride = dataRootOverride
    }

    func diagnosticDataRoot(call: LLMCall) -> URL {
        call.traceDataRoot ?? dataRootOverride ?? PersistenceCore.defaultDataRoot()
    }

    private static let sessionUsageSchema = "session.provider_usage.v1"

    package struct SessionUsageReceipt: Decodable, Sendable {
        fileprivate let schema: JSONValue?
        fileprivate let sessionId: JSONValue?
        fileprivate let provider: String
        fileprivate let model: String
        package let lastRequestInputTokens: Int
        package let requestCharacters: Int?
        package let previousTurnInputTokens: Int?
        package let turnInputDeltaTokens: Int?
        package let historyContextWindow: String?
        package let recordedAtEpochMicros: Int64?
    }

    private static func sessionUsagePath(sessionId: String, dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("session_state", isDirectory: true)
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent("provider_usage.json")
    }

    package static func readSessionUsage(sessionId: String, model: String, providerID: String?,
                                         dataRoot: URL) throws -> SessionUsageReceipt? {
        guard let id = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            throw ProviderRoutingError.configurationFailed("The session ID is invalid for a provider usage receipt.")
        }
        let path = sessionUsagePath(sessionId: id, dataRoot: dataRoot)
        guard let bytes = try ProviderStateValidation.dataIfPresent(at: path) else { return nil }
        let receipt = try JSONDecoder().decode(SessionUsageReceipt.self, from: bytes)
        let matchesRoute = receipt.model.caseInsensitiveCompare(model) == .orderedSame && receipt.provider == providerID
        guard receipt.lastRequestInputTokens >= 0, receipt.requestCharacters.map({ $0 >= 0 }) != false,
              !matchesRoute || receipt.previousTurnInputTokens.map({ $0 >= 0 }) != false else {
            throw ProviderRoutingError.configurationFailed(
                "The provider usage receipt at \(path.path) has invalid counts. Repair it before measuring context.")
        }
        guard matchesRoute else { return nil }
        try checkSessionUsageIdentity(schema: receipt.schema?.stringValue, sessionId: receipt.sessionId?.stringValue,
                                      expectedSessionId: id, at: path)
        return receipt
    }

    private static func checkSessionUsageIdentity(schema: String?, sessionId: String?, expectedSessionId: String, at path: URL) throws {
        guard schema == sessionUsageSchema, sessionId == expectedSessionId else {
            throw ProviderRoutingError.configurationFailed(
                "The provider usage receipt at \(path.path) has the wrong schema or session. Repair it before measuring context.")
        }
    }

    private struct SessionUsageReceiptWrite: Sendable {
        let path: URL
        let sessionId: String
        let value: JSONValue
        let recordedAtEpochMicros: Int64
    }

    private actor SessionUsageReceiptWriter {
        static let shared = SessionUsageReceiptWriter()



        func write(_ pending: SessionUsageReceiptWrite) async {
            do {
                try await DurableFiles.withFileLock(pending.path) {
                    await self.writeLocked(pending)
                }
            } catch {
                ModuleLog(category: "LLMCallTraceRecorder")("session usage receipt lock failed: \(error)", level: .error)
            }
        }

        private func writeLocked(_ pending: SessionUsageReceiptWrite) async {
            let existing: JSONValue
            do {
                existing = try await DurableFiles.readJSON(pending.path, ifMissing: .object([:]))
                guard let object = existing.objectValue else { throw CocoaError(.fileReadCorruptFile) }
                if !object.isEmpty {
                    try checkSessionUsageIdentity(schema: object["schema"]?.stringValue, sessionId: object["sessionId"]?.stringValue,
                                                  expectedSessionId: pending.sessionId, at: pending.path)
                } else if try ProviderStateValidation.dataIfPresent(at: pending.path) != nil {
                    throw CocoaError(.fileReadCorruptFile)
                }
            } catch {
                ModuleLog(category: "LLMCallTraceRecorder")("session usage receipt read failed: \(error)", level: .error)
                return
            }
            if case .object(let object) = existing {
                for field in ["lastRequestInputTokens", "previousTurnInputTokens"] {
                    if let value = object[field] {
                        guard case .int(let count) = value, count >= 0 else {
                            ModuleLog(category: "LLMCallTraceRecorder")("invalid \(field) in \(pending.path.path); receipt preserved", level: .error)
                            return
                        }
                    }
                }
            }
            if case .object(let object) = existing,
               case .int(let existingOrder)? = object["recordedAtEpochMicros"],
               existingOrder > pending.recordedAtEpochMicros {
                return
            }

            var persistedValue = pending.value
            if case .object(let existingObject) = existing,
               case .object(let pendingObject) = pending.value,
               case .string(let existingModel)? = existingObject["model"],
               case .string(let pendingModel)? = pendingObject["model"],
               existingModel.caseInsensitiveCompare(pendingModel) == .orderedSame,
               existingObject["provider"] == pendingObject["provider"],
               case .int(let existingTokens)? = existingObject["lastRequestInputTokens"],
               case .int(let pendingTokens)? = pendingObject["lastRequestInputTokens"] {
                var nextObject = pendingObject
                let isSameBoundTurn: Bool = {
                    guard case .string(let existingTurn)? = existingObject["turnId"],
                          case .string(let pendingTurn)? = pendingObject["turnId"],
                          pendingTurn != "unknown" else {
                        return false
                    }
                    return existingTurn == pendingTurn
                }()
                let baselineTokens: Int64
                if isSameBoundTurn,
                   case .int(let preservedBaseline)? = existingObject["previousTurnInputTokens"] {
                    baselineTokens = preservedBaseline
                } else {
                    baselineTokens = existingTokens
                }
                let (delta, overflow) = pendingTokens.subtractingReportingOverflow(baselineTokens)
                guard pendingTokens >= 0, !overflow else {
                    ModuleLog(category: "LLMCallTraceRecorder")("invalid input delta for \(pending.path.path); receipt preserved", level: .error)
                    return
                }
                nextObject["previousTurnInputTokens"] = .int(baselineTokens)
                nextObject["turnInputDeltaTokens"] = .int(delta)
                persistedValue = .object(nextObject)
            }
            do {
                try await DurableFiles.writeJSON(persistedValue, to: pending.path)
                await MainActor.run {
                    NotificationCenter.default.post(SessionUsageDidChange(sessionID: pending.sessionId), subject: pending.sessionId as NSString)
                }
            } catch {
                ModuleLog(category: "LLMCallTraceRecorder")("session usage receipt write failed: \(error)", level: .error)
            }
        }
    }

    func recordEnd(call: LLMCall, provider: String, model: String, startedAt: TimeInterval, receipt: Tally<Receipt>, error: Error?) async {
        guard !call.preview else { return }
        await Self.$requestRecorded.withValue(receipt) {
            if let publish = receipt.withLock({ $0.publish.take() }) {
                await publish(error)
            } else {
                let usage = receipt.withLock { $0.wireUsage }
                await publish(call: call, provider: provider, model: model, streaming: true, usage: usage.isEmpty ? nil : usage, ttftMs: nil,
                    durationMs: Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000), terminalError: error)
            }
        }
    }

    public func record(
        call: LLMCall,
        requestBody: Data? = nil,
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
            await self.publish(call: call, requestBody: requestBody, replayCharacters: replayCharacters, provider: provider,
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
        call: LLMCall, requestBody: Data? = nil, replayCharacters: Int = 0, provider: String, model: String, streaming: Bool,
        usage: LLMUsage?, ttftMs: Int?, durationMs: Int, decoderStatus: String? = nil, substitutedFrom: String? = nil,
        cacheMarkers: [LLMCacheMarker]? = nil, stopReason: String? = nil, errorDetail: String? = nil, terminalError: Error?
    ) async {
        let cancelled = terminalError is CancellationError
        let status = if cancelled { "cancelled" }
            else if terminalError != nil, decoderStatus == nil || decoderStatus == "ok" { "failed" }
            else { decoderStatus ?? "ok" }
        let requestShapeUnmeasured = call.requestShapeUnmeasured || (terminalError != nil && decoderStatus == nil)
        let terminalDetail = terminalError.map(ProviderFailure.diagnosticDescription)
        let accountingOverflow: Bool
        let measuredInput = usage?.logicalInputTokens()
        let measuredOutput = usage?.outputTokens
        let usageComplete = measuredInput != nil && measuredOutput != nil
        if let spent = call.spent {
            accountingOverflow = spent.withLock { total in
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
        } else { accountingOverflow = false }
        let purpose = call.purpose
        let routedSurface = call.surface
        let surface: String = {
            switch purpose {
            case "memory_interpret", "memory_held", "recall_judge", "kind_backfill": return "memory"
            case "digest", "probe": return purpose
            default: return routedSurface
            }
        }()
        let turnId = call.turn?.id ?? "unknown"
        let recordedAt = Date()
        let recordedAtISO = ISO8601DateFormatter().string(from: recordedAt)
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
        if let ttftMs { payload["ttftMs"] = .int(Int64(ttftMs)) }
        if accountingOverflow { payload["tokenAccountingOverflow"] = .bool(true) }
        payload["tokenAccounting"] = .string(usageComplete && !accountingOverflow ? "complete" : "unavailable")
        let request = Self.requestRecorded?.withLock {
            (bytes: $0.requestBytes, front: $0.requestFront, characters: $0.requestCharacters, recordsSessionUsage: $0.recordsSessionUsage)
        }
        if let bytes = request?.bytes { payload["requestBytes"] = .int(Int64(bytes)) }
        if let front = request?.front { payload["requestFront"] = .string(front) }
        let requestCharacters = (request?.characters).map { $0 + replayCharacters }
        if let requestCharacters { payload["requestCharacters"] = .int(Int64(requestCharacters)) }
        if let streamKind = LLMMessagesStreamKind.current {
            payload["streamKind"] = .string(streamKind.rawValue)
        }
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
        if let requestBody, let prefix {
            do {
                payload.merge(try RequestPrefixReceipt.payload(requestBody, prefix: prefix)) { _, actual in actual }
            } catch {
                payload["prefixReceiptError"] = .string(error.localizedDescription)
            }
        }
        if let stopReason { payload["stopReason"] = .string(stopReason) }
        if let errorDetail = cancelled ? terminalDetail : errorDetail ?? terminalDetail {
            payload["error"] = .string(String(ContextSecretContentPolicy.redactedFragment(errorDetail).prefix(4096)))
        }
        if let usage {
            payload["additiveInputCounters"] = .bool(usage.additiveInputCounters)
            if let v = usage.inputTokens { payload["inputTokens"] = .int(Int64(v)) }
            if let v = usage.outputTokens { payload["outputTokens"] = .int(Int64(v)) }
            if let v = usage.cacheReadInputTokens {
                payload["cacheReadInputTokens"] = .int(Int64(v))
                if status == "ok" { call[CacheReadPart.self]?.withLock { $0 = v } }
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
        let id = UUID().uuidString.lowercased()
        let row = TurnTraceEvent(
            kind: "llm.call", title: model, status: status, payload: .object(payload), id: id, createdAt: recordedAtISO,
            turnId: call.turn?.id, sessionId: call.session, surface: surface, turn: call.turn
        )
        let usageReceipt: SessionUsageReceiptWrite? = {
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
                value: .object(value),
                recordedAtEpochMicros: receiptOrder
            )
        }()
        await write(row, id: id, usageReceipt: usageReceipt, call: call)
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
            payload: .object(payload), createdAt: ISO8601DateFormatter().string(from: Date()),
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
