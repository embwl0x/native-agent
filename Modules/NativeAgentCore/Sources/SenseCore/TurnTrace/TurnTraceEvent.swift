import Foundation
import CryptoKit
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TurnTraceEvent.swift` | Bound canonical events using UTF-8 limits and JSON escape bounds, retaining receipt evidence and a dispatch's kept call (`called`) whole |

public struct TurnTraceEvent: Sendable, Equatable {
    public enum TerminalState: String, Sendable, Codable {
        case completed, stopped, interrupted, waiting, failed
    }
    public static let maxPayloadStringChars = 2000
    public static let toolResultInlineUTF8Bytes = 8_000
    public static let maxPayloadBytes = 12 * 1024
    package static let calledKey = "called"
    package static let calledBytes = 16 * 1024
    private static let maxEnvelopeFieldUTF8Bytes = 480
    private static let maxEnvelopeFieldJSONBytes = 512
    private static let maxEscapedBytesPerUTF8Byte = 6
    private static let oversizedPreviewBytes = 6 * 1024

    package enum Steering: TurnPart {
        package static let unset: (@Sendable (Turn) -> String?)? = nil
    }

    public let turnId: String
    public let ts: Date
    public let kind: String
    package static let dispatchSettledKind = "tool.dispatch.settled"
    private static let checkpointProseSavedKey = "checkpointProseSaved"
    package static let terminalKinds: Set<String> = ["turn.terminal", "turn.cancelled", "turn.failed"]
    public static func isTerminalKind(_ kind: String) -> Bool { terminalKinds.contains(kind) }
    public let sessionId: String?
    public let surface: String?
    public let destinationId: String?
    public let threadId: String?
    public let payload: JSONValue
    package var actAccount: JSONValue?
    internal var diagnostic: [String: JSONValue] = [:]

    struct TerminalVerdict {
        let state: TerminalState
        let proseSaved: Bool

        var isReply: Bool { state == .completed || state == .waiting }
        var confirmsCheckpointProse: Bool { isReply || proseSaved }
    }

    func checkedTerminalVerdict() throws -> TerminalVerdict? {
        guard Self.isTerminalKind(kind) else { return nil }
        let unreadable = PersistenceCoreError.ioFailure("Turn \(turnId)'s terminal verdict is unreadable. Its checkpoint remains owed.")
        guard let fields = payload.objectValue else { throw unreadable }
        let pending = fields["repairPending"]
        let prose = fields[Self.checkpointProseSavedKey]
        guard pending == nil || pending?.boolValue != nil, prose == nil || prose?.boolValue != nil else { throw unreadable }
        if pending == .bool(true) || fields["status"] == .string("abandoned") { return nil }
        guard let status = fields["status"]?.stringValue, let state = TerminalState(rawValue: status) else { throw unreadable }
        switch (kind, state) {
        case ("turn.terminal", _), ("turn.cancelled", .stopped), ("turn.cancelled", .interrupted),
             ("turn.failed", .failed), ("turn.failed", .interrupted):
            return TerminalVerdict(state: state, proseSaved: prose == .bool(true))
        default:
            throw unreadable
        }
    }

    package var isReplyTerminal: Bool { (try? checkedTerminalVerdict())?.isReply == true }
    package var confirmsCheckpointProse: Bool { (try? checkedTerminalVerdict())?.confirmsCheckpointProse == true }
    package var terminalState: TerminalState? { (try? checkedTerminalVerdict())?.state }

    package func confirmingCheckpointProse() -> Self {
        addingBoundedPayloadField(Self.checkpointProseSavedKey, .bool(true))
    }

    func addingBoundedPayloadField(_ key: String, _ value: JSONValue) -> Self {
        guard case .object(var fields) = payload else { return self }
        fields[key] = value
        let bounded = Self.boundPayload(.object(fields), turnId: turnId, ts: ts, kind: kind, sessionId: sessionId,
            surface: surface, destinationId: destinationId, threadId: threadId, boundLeaf: { $0 })
        var event = Self(canonicalTurnId: turnId, ts: ts, canonicalKind: kind, canonicalSessionId: sessionId,
            canonicalSurface: surface, canonicalDestinationId: destinationId, canonicalThreadId: threadId, boundedPayload: bounded)
        event.diagnostic = diagnostic
        event.actAccount = actAccount
        return event
    }

    public init(
        kind: String, title: String, status: String, payload: JSONValue,
        id: String = UUID().uuidString.lowercased(), createdAt: String, ts: Date = Date(),
        turnId: String? = nil, sessionId: String? = nil,
        surface: String? = nil, turn: Turn?
    ) {
        let turnId = turnId ?? turn?.id
        let sessionId = sessionId ?? turn?.session
        if let turnId, turnId != "unknown" {
            self.init(turnId: turnId, ts: ts, kind: kind, sessionId: sessionId, surface: surface,
                payload: payload, turn: turn)
        } else {
            self.init(canonicalTurnId: "unknown", ts: ts, canonicalKind: kind,
                canonicalSessionId: sessionId, canonicalSurface: surface,
                canonicalDestinationId: nil, canonicalThreadId: nil, boundedPayload: payload)
        }
        diagnostic = ["id": .string(id), "title": .string(title),
                      "status": .string(status), "createdAt": .string(createdAt)]
    }

    public init(
        turnId: String,
        ts: Date = Date(),
        kind: String,
        sessionId: String? = nil,
        surface: String? = nil,
        destinationId: String? = TurnTraceContext.destinationId,
        threadId: String? = TurnTraceContext.threadId,
        payload: JSONValue = .object([:]),
        turn: Turn?
    ) {
        let boundedTurnID = Self.boundEnvelopeString(turnId)
        let boundedKind = Self.boundEnvelopeString(kind)
        let boundedSessionID = sessionId.map(Self.boundEnvelopeString)
        let boundedSurface = surface.map(Self.boundEnvelopeString)
        let destination: String?
        let thread: String?
        if let turn {
            let route = turn.traceReplyRoute?(turn)
            destination = route?.destinationId
            thread = route?.threadId
        } else {
            destination = destinationId
            thread = threadId
        }
        let boundedDestination = destination.map(Self.boundEnvelopeString)
        let boundedThread = thread.map(Self.boundEnvelopeString)
        var payload = payload
        if let turn, turn.id == turnId, Self.isTerminalKind(boundedKind), case .object(var fields) = payload {
            if let part = turn.partID { fields["part"] = .string(part) }
            if let steering = turn[Steering.self] {
                if let steer = steering(turn) { fields["steered_by"] = .string(steer) }
            } else {
                fields["steering_error"] = .string("This turn has no steering reader.")
            }
            payload = .object(fields)
        }
        self.turnId = boundedTurnID
        self.ts = ts
        self.kind = boundedKind
        self.sessionId = boundedSessionID
        self.surface = boundedSurface
        self.destinationId = boundedDestination
        self.threadId = boundedThread
        self.payload = TurnTraceEvent.boundPayload(
            payload,
            turnId: boundedTurnID,
            ts: ts,
            kind: boundedKind,
            sessionId: boundedSessionID,
            surface: boundedSurface,
            destinationId: boundedDestination,
            threadId: boundedThread
        )
    }

    private init(
        canonicalTurnId: String,
        ts: Date,
        canonicalKind: String,
        canonicalSessionId: String?,
        canonicalSurface: String?,
        canonicalDestinationId: String?,
        canonicalThreadId: String?,
        boundedPayload: JSONValue
    ) {
        self.turnId = canonicalTurnId
        self.ts = ts
        self.kind = canonicalKind
        self.sessionId = canonicalSessionId
        self.surface = canonicalSurface
        self.destinationId = canonicalDestinationId
        self.threadId = canonicalThreadId
        self.payload = boundedPayload
    }

    private static func boundPayload(
        _ value: JSONValue,
        turnId: String,
        ts: Date,
        kind: String,
        sessionId: String?,
        surface: String?,
        destinationId: String? = nil,
        threadId: String? = nil,
        boundLeaf: (String) -> String = TurnTraceEvent.boundString
    ) -> JSONValue {
        let byteLimit = rowByteLimit(kind: kind, payload: value)
        let summaryThreshold = kind == "llm.call" ? byteLimit : maxPayloadBytes
        let leafBound: JSONValue
        var called: JSONValue?
        if kind == "llm.call" {
            leafBound = value
        } else if ["context.snapshot", "tool.dispatch", dispatchSettledKind].contains(kind), case .object(var fields) = value {
            if kind == "tool.dispatch", let kept = fields.removeValue(forKey: calledKey),
               (try? kept.serializedData(pretty: false).count).map({ $0 <= calledBytes }) == true {
                called = kept
            }
            var bounded: [String: JSONValue] = [:]
            for (key, field) in fields {
                let result = kind == "tool.dispatch" && key == "result"
                    && field.stringValue.map { $0.utf8.count <= toolResultInlineUTF8Bytes } == true
                let settled = kind == dispatchSettledKind && key == "receipt"
                    && (try? field.serializedData(pretty: false).count).map { $0 <= toolResultInlineUTF8Bytes } == true
                bounded[key] = (kind == "context.snapshot" && key == "feelingFrame") || result || settled ? field : field.mapStrings(boundLeaf)
            }
            leafBound = .object(bounded)
        } else {
            leafBound = value.mapStrings(boundLeaf)
        }
        guard (try? JSONValue.object(ordinaryEnvelope(
                payload: leafBound,
                turnId: turnId,
                ts: ts,
                kind: kind,
                sessionId: sessionId,
                surface: surface,
                destinationId: destinationId,
                threadId: threadId
              )).serializedData(pretty: false).count + 1).map({ $0 > summaryThreshold }) == true,
              let serialized = try? leafBound.serializedData(pretty: false) else {
            guard let called, case .object(var fields) = leafBound else { return leafBound }
            fields[calledKey] = called
            return .object(fields)
        }

        var summary: [String: JSONValue] = [
            "_truncated": .bool(true),
            "_originalBytes": .int(Int64(serialized.count)),
            "_sha256": .string(
                SHA256.hash(data: serialized)
                    .map { String(format: "%02x", $0) }
                    .joined()
            ),
            "_preview": .string(
                String(decoding: serialized.prefix(oversizedPreviewBytes), as: UTF8.self)
                + "…[payload byte limit]"
            ),
        ]
        if case .object(let object) = leafBound {
            if kind == "tool.dispatch" {
                summary["result"] = object["result"]
                summary["face"] = object["face"]
                summary[calledKey] = called
            }
            if kind == "context.snapshot", let frame = object["feelingFrame"] {
                summary["feelingFrame"] = frame
            }
            if kind == "llm.call" {
                for (key, field) in object {
                    switch field {
                    case .array, .object: continue
                    default: summary[key] = field
                    }
                }
            }
            let stableKeys = [
                "schema", "phase", "status", "name", "tool", "stage", checkpointProseSavedKey, "repairPending",
                "milestone", "provider", "model", "resultClass",
                "durationMs", "elapsedMs", "inputTokens", "outputTokens",
                "argKeys", "shown", "step", "receipt", "result_recovery", "parentId", "automaticOrigin", "cacheMarkers", "dispatchCoverage",
                "invocationID", "callID", "result_retention_failed",
                "containsCognitiveSubstrate", "cognitiveCapsuleBytes", "cognitiveCue",
                "toolSchemaCount", "toolSchemaParameterBytes",
                "toolSchemaMaterialBytes", "toolSchemaFingerprintSHA256",
                "promptFingerprintSHA256", "systemTotalBytes", "systemTotalChars",
                "snapshotBoundary", "wireMessageCount",
                "stableBytes", "dynamicBytes", "userMessageBytes",
                "userBlockBytes", "preparationMs",
                "promptTextBytes", "imagePayloadBytes", "segmented",
                "historyMessageBytes", "historyMessageCount",
                "volatileBlockBytes", "personaSourceBytes", "memoryRecall",
                "toolCatalogSystemBytes", "toolCatalogBriefBytes", "toolCatalogMeasurementError",
            ]
            for key in stableKeys {
                guard let field = object[key],
                      let bytes = try? field.serializedData(pretty: false),
                      bytes.count <= (["receipt", "toolCatalogMeasurementError"].contains(key) ? 8_192 : 1_024) else { continue }
                summary[key] = field
            }
        }
        var previewBytes = min(oversizedPreviewBytes, serialized.count)
        while true {
            summary["_preview"] = .string(
                String(decoding: serialized.prefix(previewBytes), as: UTF8.self)
                + "…[payload byte limit]"
            )
            let bounded = JSONValue.object(summary)
            let rowBytes = (try? JSONValue.object(ordinaryEnvelope(
                payload: bounded,
                turnId: turnId,
                ts: ts,
                kind: kind,
                sessionId: sessionId,
                surface: surface,
                destinationId: destinationId,
                threadId: threadId
            )).serializedData(pretty: false).count + 1) ?? Int.max
            if rowBytes <= byteLimit { return bounded }
            guard previewBytes > 0 else { break }
            previewBytes = max(0, previewBytes - max(256, rowBytes - byteLimit + 64))
        }

        summary.removeValue(forKey: "_preview")
        for key in [
            calledKey, "argKeys", "outputTokens", "inputTokens",
            "elapsedMs", "durationMs", "resultClass", "provider", "milestone",
            "stage", "tool", "face", "name", "status", "phase",
        ] {
            let candidate = JSONValue.object(summary)
            if (try? JSONValue.object(ordinaryEnvelope(
                payload: candidate,
                turnId: turnId,
                ts: ts,
                kind: kind,
                sessionId: sessionId,
                surface: surface,
                destinationId: destinationId,
                threadId: threadId
            )).serializedData(pretty: false).count + 1).map({ $0 <= byteLimit }) == true {
                return candidate
            }
            if key != "status" || !isTerminalKind(kind) { summary.removeValue(forKey: key) }
        }
        return .object(summary)
    }

    private static func rowByteLimit(kind: String, payload: JSONValue) -> Int {
        if kind == "tool.dispatch" {
            return maxPayloadBytes + maxEscapedBytesPerUTF8Byte * toolResultInlineUTF8Bytes
        }
        if kind == "llm.call" || (kind == "context.snapshot" && payload.objectValue?["feelingFrame"] != nil) {
            return JSONLLineCaps.traceMaximumBytes
        }
        return maxPayloadBytes
    }

    static func ordinaryEnvelope(
        payload: JSONValue,
        turnId: String,
        ts: Date,
        kind: String,
        sessionId: String?,
        surface: String?,
        destinationId: String? = nil,
        threadId: String? = nil
    ) -> [String: JSONValue] {
        var row: [String: JSONValue] = [
            "turnId": .string(turnId),
            "ts": .string(ts.formatted(fractionalISO8601)),
            "kind": .string(kind),
            "payload": payload,
        ]
        if let sessionId { row["sessionId"] = .string(sessionId) }
        if let surface { row["surface"] = .string(surface) }
        if let destinationId { row["destinationId"] = .string(destinationId) }
        if let threadId { row["threadId"] = .string(threadId) }
        return row
    }

    private static func omittedCharacterCount(_ s: String) -> Int {
        guard s.utf8.count > maxPayloadStringChars else { return 0 }
        return max(0, s.count - maxPayloadStringChars)
    }

    private static func boundString(_ s: String) -> String {
        let omitted = omittedCharacterCount(s)
        guard omitted > 0 else { return s }
        return String(s.prefix(maxPayloadStringChars)) + omissionSuffix(omitted)
    }

    private static func omissionSuffix(_ count: Int) -> String { "…[+\(count) chars]" }

    private static func boundSavedString(_ s: String) -> String {
        s.utf8.count <= maxPayloadStringChars || hasOmissionSuffix(s) ? s : boundString(s)
    }

    private static func hasOmissionSuffix(_ s: String) -> Bool {
        guard s.hasSuffix(" chars]"), let marker = s.range(of: "…[+", options: [.literal, .backwards]),
              let omitted = Int(s[marker.upperBound...].dropLast(7)), omitted > 0,
              s.utf8[marker.lowerBound...].elementsEqual(omissionSuffix(omitted).utf8) else { return false }
        return String(decoding: s.utf8[..<marker.lowerBound], as: UTF8.self).count == maxPayloadStringChars
    }

    private static func boundEnvelopeString(_ value: String) -> String {
        let byteCount = value.utf8.count
        if byteCount <= maxEnvelopeFieldUTF8Bytes,
           2 + maxEscapedBytesPerUTF8Byte * byteCount <= maxEnvelopeFieldJSONBytes
            || (try? JSONValue.string(value).serializedData(pretty: false).count)
                .map({ $0 <= maxEnvelopeFieldJSONBytes }) == true {
            return value
        }

        let source = Data(value.utf8)
        var prefixBytes = min(source.count, maxEnvelopeFieldUTF8Bytes)
        while prefixBytes >= 0 {
            guard let prefix = String(data: source.prefix(prefixBytes), encoding: .utf8) else {
                prefixBytes -= 1
                continue
            }
            let marker = "…[+\(source.count - prefixBytes) bytes]"
            let candidate = prefix + marker
            let utf8Count = candidate.utf8.count
            let jsonCount = try? JSONValue.string(candidate).serializedData(pretty: false).count
            if utf8Count <= maxEnvelopeFieldUTF8Bytes,
               jsonCount.map({ $0 <= maxEnvelopeFieldJSONBytes }) == true {
                return candidate
            }
            prefixBytes -= max(1, utf8Count - maxEnvelopeFieldUTF8Bytes)
        }
        return "…[+\(source.count) bytes]"
    }

    public init?(jsonRow value: JSONValue) {
        self.init(persistedJSONRow: value, physicalByteCount: 0)
    }

    public init?(persistedJSONRow value: JSONValue, physicalByteCount: Int, at: Date? = nil) {
        guard case .object(let obj) = value,
              case .string(let recordedTurnId)? = obj["turnId"],
              case .string(let kind)? = obj["kind"],
              case .string(let tsString)? = obj["ts"],
              let ts = at ?? Self.parseISO8601(tsString)
        else { return nil }
        let turnId = kind == SessionIdentityTrace.kind && recordedTurnId == "unbound" ? "unknown" : recordedTurnId
        let sessionId: String? = if case .string(let value)? = obj["sessionId"] {
            value
        } else {
            nil
        }
        let surface: String? = if case .string(let value)? = obj["surface"] {
            value
        } else {
            nil
        }
        let destinationId: String? = if case .string(let value)? = obj["destinationId"] {
            value
        } else {
            nil
        }
        let threadId: String? = if case .string(let value)? = obj["threadId"] {
            value
        } else {
            nil
        }
        let payload = obj["payload"] ?? .object([:])
        let boundedTurnID = Self.boundEnvelopeString(turnId)
        let boundedKind = Self.boundEnvelopeString(kind)
        let boundedSessionID = sessionId.map(Self.boundEnvelopeString)
        let boundedSurface = surface.map(Self.boundEnvelopeString)
        let boundedDestination = destinationId.map(Self.boundEnvelopeString)
        let boundedThread = threadId.map(Self.boundEnvelopeString)
        let envelopeIsCanonical = boundedTurnID == turnId && boundedKind == kind && boundedSessionID == sessionId
            && boundedSurface == surface && boundedDestination == destinationId && boundedThread == threadId
        let payloadIsCanonical = physicalByteCount > 0 && physicalByteCount <= Self.rowByteLimit(kind: kind, payload: payload)
            && envelopeIsCanonical && (kind == "llm.call" || !Self.hasOversizedStringLeaf(payload, kind: kind))
        let bounded = payloadIsCanonical ? payload : Self.boundPayload(payload, turnId: boundedTurnID, ts: ts, kind: boundedKind,
            sessionId: boundedSessionID, surface: boundedSurface, destinationId: boundedDestination, threadId: boundedThread,
            boundLeaf: Self.boundSavedString)
        self.init(canonicalTurnId: boundedTurnID, ts: ts, canonicalKind: boundedKind, canonicalSessionId: boundedSessionID,
            canonicalSurface: boundedSurface, canonicalDestinationId: boundedDestination, canonicalThreadId: boundedThread, boundedPayload: bounded)
        diagnostic = obj.filter { ["id", "title", "status", "createdAt", "transitionId"].contains($0.key) }
    }

    private static func hasOversizedStringLeaf(_ value: JSONValue, kind: String? = nil) -> Bool {
        switch value {
        case .string(let string):
            return omittedCharacterCount(string) > 0 && !hasOmissionSuffix(string)
        case .array(let values):
            return values.contains { hasOversizedStringLeaf($0) }
        case .object(let values):
            return values.contains { key, child in
                !(kind == "context.snapshot" && key == "feelingFrame") && !(kind == "tool.dispatch" && key == calledKey)
                    && hasOversizedStringLeaf(child)
            }
        case .null, .bool, .int, .double:
            return false
        }
    }

    public static func parseISO8601(_ s: String) -> Date? {
        if let d = try? fractionalISO8601.parse(s) { return d }
        return try? Date.ISO8601FormatStyle().parse(s)
    }

    static let fractionalISO8601 = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    public var jsonRow: JSONValue {
        if turnId == "unknown", !diagnostic.isEmpty {
            return .object(diagnostic.merging(["kind": .string(kind), "payload": payload]) { _, current in current })
        }
        let obj = Self.ordinaryEnvelope(payload: payload, turnId: turnId, ts: ts, kind: kind,
            sessionId: sessionId, surface: surface, destinationId: destinationId, threadId: threadId)
        return .object(obj.merging(diagnostic) { _, receipt in receipt })
    }
}
