import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `ContextReceiptProjection.swift` | Context receipt from turn evidence and the checked session selection, independent of composer refresh |

public struct ComposerContextReceiptRow: Identifiable, Equatable, Sendable {
    public let kind: ContextReceiptFace.Part.ID
    public let label: String
    public let detail: String?
    public let bytes: Int?
    public var tokens: Int? = nil
    public var measured = false
    public var count: Int? = nil

    public var id: String { label }
}

public struct ComposerContextReceipt: Equatable, Sendable {
    public var turnId: String? = nil
    public let model: String?
    public let ranAt: Date
    public let rows: [ComposerContextReceiptRow]
    public let assembledBytes: Int?
    public let lastRequestTokens: Int?
    public let bytesPerToken: Double?
    public var windowTokens: Int? = nil
    public var nativeWindowTokens: Int? = nil
    public var windowModelName: String? = nil

    public func share(_ row: ComposerContextReceiptRow) -> Double? { share(tokens: row.tokens) }

    public func share(tokens: Int?) -> Double? {
        guard let tokens, let windowTokens, windowTokens > 0 else { return nil }
        return Double(tokens) / Double(windowTokens)
    }
}

public enum ComposerContextReceiptState: Equatable, Sendable {
    case waiting
    case noTurn
    case outsideSearch
    case unavailable(String)
    case receipt(ComposerContextReceipt)
}


public enum ContextReceipts {
    private static let snapshotKind = "context.snapshot"
    private static let callKind = "llm.call"
    private static let pointerKind = "context.tool_result.pointer"
    private static let acceptanceKind = TurnLifecycleMilestone.turnAccepted.rawValue
    private static let evidenceKinds = [acceptanceKind, snapshotKind, callKind, pointerKind] + TurnTraceEvent.terminalKinds.sorted()
    public static let rowLimit = 20_000
    public static let nearRowLimit = 2_000

    private static func load(sessionId: String, dataRoot: URL) async throws -> ComposerContextReceiptState {
        let near = try await load(sessionId: sessionId, dataRoot: dataRoot, rowLimit: nearRowLimit)
        if case .outsideSearch = near {
            return try await load(sessionId: sessionId, dataRoot: dataRoot, rowLimit: rowLimit)
        }
        return near
    }

    private static func load(sessionId: String, dataRoot: URL, rowLimit: Int) async throws -> ComposerContextReceiptState {
        guard !sessionId.isEmpty else { return .noTurn }
        let reader = TurnTraceRecentReader(dataRootOverride: dataRoot, rowLimit: rowLimit)
        let read = try await reader.read(history: true, kinds: evidenceKinds, sessionID: sessionId, includeFirstRetainedAt: false)
        guard read.unreadable == 0 else {
            return .unavailable("The turn trace for this conversation contains unreadable Context evidence.")
        }
        guard let turnId = read.events.last(where: { $0.kind == acceptanceKind })?.turnId else { return .outsideSearch }
        let inFlight = ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).contains { $0.sessionId == sessionId && $0.turnId == turnId }
        return project(events: read.events, sessionId: sessionId, turnId: turnId, inFlight: inFlight)
    }

    private static func project(
        events: [TurnTraceEvent], sessionId: String, turnId: String, inFlight: Bool
    ) -> ComposerContextReceiptState {
        guard let first = events.firstIndex(where: {
            $0.kind == snapshotKind && $0.turnId == turnId
        }) else {
            if inFlight, !events.contains(where: { $0.turnId == turnId && TurnTraceEvent.isTerminalKind($0.kind) }) { return .waiting }
            return .unavailable("The accepted turn has no recorded context snapshot.")
        }
        guard case .object(let payload) = events[first].payload else {
            return .unavailable("context.snapshot has no valid payload object")
        }
        let snapshot = events[first]

        var calls: [[String: JSONValue]] = []
        for event in events where event.kind == callKind && event.turnId == turnId && event.surface == snapshot.surface && event.ts >= snapshot.ts {
            guard case .object(let call) = event.payload else {
                return .unavailable("llm.call has no valid payload object")
            }
            if let shape = call["requestShape"], shape != .null {
                guard case .string = shape else { return .unavailable("llm.call has no valid requestShape") }
            }
            guard call["requestShape"]?.nonemptyString != "unmeasured",
                  call["tools.wireSchemaBytes"] != nil || call["shapeVersion"] != nil else { continue }
            calls.append(call)
        }
        let previousHistoryBytes = events[..<first].last(where: {
            $0.kind == snapshotKind && $0.sessionId == sessionId && $0.turnId != turnId
        }).flatMap { event -> Int? in
            guard case .object(let previous) = event.payload else { return nil }
            return int(previous, "historyMessageBytes")
        }
        let pointed = events.contains {
            $0.kind == pointerKind && $0.turnId == turnId
        }
        if let failure = payload["toolCatalogMeasurementError"]?.nonemptyString {
            return .unavailable("Tool catalog measurement is unavailable: " + failure)
        }
        do {
            var reading = try receipt(
                payload: payload,
                ranAt: snapshot.ts,
                pointedMidTurn: pointed,
                calls: calls,
                previousHistoryBytes: previousHistoryBytes
            )
            reading.turnId = turnId
            return .receipt(reading)
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    public static func receipt(
        payload: [String: JSONValue],
        ranAt: Date,
        pointedMidTurn: Bool,
        calls: [[String: JSONValue]] = [],
        previousHistoryBytes: Int? = nil
    ) throws -> ComposerContextReceipt {
        let source = try JSONRow(.object(payload))
        for key in ["systemTotalBytes", "dynamicBytes", "userMessageBytes", "imagePayloadBytes",
                    "toolSchemaMaterialBytes", "personaSourceBytes", "toolSchemaCount"] {
            guard let count = try source.optionalInt(key), count >= 0 else {
                throw JSONRow.Malformed.field(key)
            }
        }
        for key in ["toolCatalogSystemBytes", "toolCatalogBriefBytes", "volatileBlockBytes",
                    "historyMessageBytes", "historyMessageCount", "imageBlockCount"] {
            if let count = try source.optionalInt(key), count < 0 { throw JSONRow.Malformed.field(key) }
        }
        let model = try source.string("model")
        guard !model.isEmpty else { throw JSONRow.Malformed.field("model") }
        _ = try source.optionalString("historyDelivery")
        _ = try source.optionalString("toolCatalogMeasurementError")
        guard let raw = source.optionalValue("memoryRecall") else { throw JSONRow.Malformed.field("memoryRecall") }
        let recall = try JSONRow(raw)
        let recallOutcome = try recall.string("outcome")
        guard let count = try recall.optionalInt("injectedHitCount"), count >= 0 else {
            throw JSONRow.Malformed.field("memoryRecall.injectedHitCount")
        }
        for call in calls {
            let row = try JSONRow(.object(call))
            _ = try row.string("provider")
            _ = try row.optionalBool("additiveInputCounters")
            for key in ["inputTokens", "cacheReadInputTokens", "cacheCreationInputTokens", "tools.wireSchemaBytes"] {
                if let count = try row.optionalInt(key), count < 0 { throw JSONRow.Malformed.field(key) }
            }
        }
        let catalogInSystem = int(payload, "toolCatalogSystemBytes")
        let catalogInBrief = int(payload, "toolCatalogBriefBytes")
        let toolsAsText = catalogInSystem != nil
            || calls.first.flatMap { int($0, "tools.wireSchemaBytes") } == 0
        if toolsAsText {
            guard catalogInSystem != nil else { throw JSONRow.Malformed.field("toolCatalogSystemBytes") }
            guard catalogInBrief != nil else { throw JSONRow.Malformed.field("toolCatalogBriefBytes") }
        }
        let toolBytes = toolsAsText
            ? catalogInSystem.flatMap { system in catalogInBrief.flatMap { sum(system, $0) } }
            : int(payload, "toolSchemaMaterialBytes")
        let systemBytes = int(payload, "systemTotalBytes").flatMap { total in
            toolsAsText ? catalogInSystem.flatMap { difference(total, $0) } : total
        }
        let briefBytes = int(payload, "volatileBlockBytes").flatMap { total in
            toolsAsText ? catalogInBrief.flatMap { difference(total, $0) } : total
        }
        let dynamicBytes = int(payload, "dynamicBytes")
        let ridesBrief = int(payload, "volatileBlockBytes").map { $0 > 0 && $0 == dynamicBytes } == true
        let endsInstructions = try source.optionalString("volatileDelivery")
            == ConversationPrefixSeeding.VolatileDelivery.instructionsTail.rawValue
        let stableBytes = int(payload, "stableBytes")
        let personaBytes = endsInstructions ? stableBytes
            : ridesBrief ? systemBytes
            : dynamicBytes.flatMap { dynamic in systemBytes.flatMap { difference($0, dynamic) } }
        let fedBytes = endsInstructions ? int(payload, "systemTotalBytes").flatMap { total in stableBytes.flatMap { difference(total, $0) } }
            : ridesBrief ? briefBytes
            : dynamicBytes.flatMap { dynamic in briefBytes.flatMap { sum(dynamic, $0) } }
        let historyBytes = int(payload, "historyMessageBytes")
        let userBytes = int(payload, "userMessageBytes")
        let imagePayloadBytes = int(payload, "imagePayloadBytes")
        let imageFree = imagePayloadBytes == 0
        let imageBytes = imagePayloadBytes.flatMap { $0 > 0 ? $0 : nil }
        let assembled = [systemBytes, endsInstructions ? 0 : briefBytes, toolBytes, historyBytes, userBytes, imagePayloadBytes]
            .reduce(Optional(0)) { total, bytes in total.flatMap { total in bytes.flatMap { sum(total, $0) } } }

        let firstTokens = calls.first.flatMap(inputTokens)
        let lastTokens = calls.last.flatMap(inputTokens)
        let tokensPerByte: Double? = {
            guard let firstTokens, let assembled, assembled > 0, imageFree else { return nil }
            return Double(firstTokens) / Double(assembled)
        }()
        func tokens(_ bytes: Int?) -> Int? {
            guard let bytes, let tokensPerByte else { return nil }
            return Int(exactly: (Double(bytes) * tokensPerByte).rounded())
        }
        let historyGrowth: Int? = {
            guard let historyBytes, let previousHistoryBytes,
                  previousHistoryBytes >= 0, historyBytes > previousHistoryBytes else { return nil }
            return tokens(historyBytes - previousHistoryBytes)
        }()

        var rows = [
            ComposerContextReceiptRow(
                kind: .system,
                label: "System and persona",
                detail: personaDetail(payload, tokens: tokens),
                bytes: personaBytes
            ),
            ComposerContextReceiptRow(
                kind: .fed,
                label: "Fed this turn",
                detail: fedBytes == nil ? "volatileBlockBytes unavailable" : "pinned facts, recalled memories, inner state and the clock",
                bytes: fedBytes
            ),
            ComposerContextReceiptRow(
                kind: .memory,
                label: "Memory recall",
                detail: recallDetail(payload),
                bytes: nil,
                count: ["hits", "contextFlow", "zeroHits"].contains(recallOutcome) ? count : nil
            ),
            ComposerContextReceiptRow(
                kind: .tools,
                label: "Tools",
                detail: toolDetail(payload, asText: toolsAsText, measured: toolBytes != nil),
                bytes: toolBytes
            ),
            ComposerContextReceiptRow(
                kind: .history,
                label: "Conversation history",
                detail: historyDetail(payload, pointedMidTurn: pointedMidTurn, growth: historyGrowth),
                bytes: historyBytes
            ),
            ComposerContextReceiptRow(
                kind: .message,
                label: "Your message",
                detail: nil,
                bytes: userBytes
            ),
            ComposerContextReceiptRow(
                kind: .images,
                label: "Images",
                detail: imageDetail(payload),
                bytes: imageBytes
            ),
        ].filter { $0.bytes != nil || $0.detail != nil }

        let partitionBytes = [personaBytes, fedBytes, toolBytes, historyBytes, userBytes]
            .reduce(Optional(0)) { total, bytes in total.flatMap { total in bytes.flatMap { sum(total, $0) } } }
        if let firstTokens, let partitionBytes, partitionBytes > 0, imageFree {
            var prefix = 0
            var assigned = 0
            rows = rows.map { row in
                var row = row
                guard let bytes = row.bytes, let next = sum(prefix, bytes), next <= partitionBytes else { return row }
                prefix = next
                let product = UInt(firstTokens).multipliedFullWidth(by: UInt(prefix))
                let cumulative = UInt(partitionBytes).dividingFullWidth(product).quotient
                if let boundary = Int(exactly: cumulative) {
                    row.tokens = boundary - assigned
                    assigned = boundary
                }
                return row
            }
        }

        if let firstTokens, let lastTokens, lastTokens > firstTokens, calls.count > 1 {
            let more = calls.count - 1
            rows.append(ComposerContextReceiptRow(
                kind: .toolRounds,
                label: "Tool rounds this turn",
                detail: more == 1 ? "1 more request, provider count" : "\(more) more requests, provider count",
                bytes: nil,
                tokens: lastTokens - firstTokens,
                measured: true
            ))
        }

        return ComposerContextReceipt(
            model: payload["model"]?.nonemptyString,
            ranAt: ranAt,
            rows: rows,
            assembledBytes: assembled,
            lastRequestTokens: lastTokens,
            bytesPerToken: tokensPerByte.flatMap { $0 > 0 ? 1 / $0 : nil }
        )
    }

    private static func inputTokens(_ call: [String: JSONValue]) -> Int? {
        guard let provider = call["provider"]?.nonemptyString,
              case .bool(let additive)? = call["additiveInputCounters"] else { return nil }
        return LLMUsage(
            inputTokens: int(call, "inputTokens"),
            cacheReadInputTokens: int(call, "cacheReadInputTokens"),
            cacheCreationInputTokens: int(call, "cacheCreationInputTokens"),
            additiveInputCounters: additive
        ).logicalInputTokens()
    }


    private static func personaDetail(
        _ payload: [String: JSONValue],
        tokens: (Int?) -> Int?
    ) -> String? {
        guard let bytes = int(payload, "personaSourceBytes"), bytes > 0 else { return nil }
        let size = tokens(bytes).map {
            "\(formatTokens($0, approximate: true)) tokens"
        } ?? "\(ComposerContextReceiptPresentation.exact(bytes)) bytes"
        return "including \(size) of persona"
    }

    private static func toolDetail(
        _ payload: [String: JSONValue],
        asText: Bool,
        measured: Bool
    ) -> String? {
        guard let count = int(payload, "toolSchemaCount") else { return nil }
        let tools = count == 1 ? "1 tool" : "\(count) tools"
        guard asText else { return "\(tools) on the wire" }
        return measured ? "\(tools), one text line each; no schemas sent" : "\(tools) as text lines, inside the rows above"
    }

    private static func recallDetail(_ payload: [String: JSONValue]) -> String? {
        guard case .object(let recall)? = payload["memoryRecall"] else { return nil }
        let injected = int(recall, "injectedHitCount")
        switch recall["outcome"]?.nonemptyString {
        case "notConfigured": return "not configured"
        case "error": return "recall failed"
        case "unknown": return "not recorded"
        case "zeroHits": return "no hits"
        case "hits", "contextFlow":
            guard let injected else { return "injectedHitCount unavailable" }
            return injected == 1 ? "1 memory injected" : "\(injected) memories injected"
        default: return nil
        }
    }

    private static func historyDetail(
        _ payload: [String: JSONValue],
        pointedMidTurn: Bool,
        growth: Int?
    ) -> String {
        var kept = count(payload, "historyMessageCount", one: "message kept", many: "messages kept")
            ?? deliveryDetail(payload)
        if let kept0 = kept, let growth {
            kept = "\(kept0) · grew \(formatTokens(growth, approximate: true)) last turn"
        }
        guard let kept else { return pointedMidTurn ? "older result bodies kept as pointers" : "not recorded" }
        return pointedMidTurn ? "\(kept), older result bodies kept as pointers" : kept
    }

    private static func deliveryDetail(_ payload: [String: JSONValue]) -> String? {
        switch payload["historyDelivery"]?.nonemptyString {
        case "systemPrompt": "this lane carries history inside the system prompt"
        case "none": "no earlier turns"
        default: nil
        }
    }

    private static func imageDetail(_ payload: [String: JSONValue]) -> String? {
        guard let images = int(payload, "imageBlockCount"), images > 0 else { return nil }
        return images == 1 ? "1 image" : "\(images) images"
    }

    private static func count(
        _ payload: [String: JSONValue],
        _ key: String,
        one: String,
        many: String
    ) -> String? {
        guard let value = int(payload, key) else { return nil }
        return value == 1 ? "1 \(one)" : "\(value) \(many)"
    }


    private static func int(_ payload: [String: JSONValue], _ key: String) -> Int? {
        guard let value = payload[key]?.exactIntegerValue, value >= 0 else { return nil }
        return value
    }

    private static func sum(_ lhs: Int, _ rhs: Int) -> Int? {
        let result = lhs.addingReportingOverflow(rhs)
        return result.overflow ? nil : result.partialValue
    }

    private static func difference(_ lhs: Int, _ rhs: Int) -> Int? {
        guard lhs >= rhs else { return nil }
        return lhs - rhs
    }

    public static func formatTokens(_ count: Int, approximate: Bool) -> String {
        let text: String
        if count < 1_000 {
            text = "\(count)"
        } else if count < 100_000 {
            text = String(format: "%.1fk", Double(count) / 1_000)
        } else {
            text = "\(Int((Double(count) / 1_000).rounded()))k"
        }
        return approximate ? "~" + text : text
    }
}

extension ContextReceipts {
    public static func read(sessionId: String, providers: ProvidersFacade) async -> ComposerContextReceiptState {
        do {
            let dataRoot = providers.dataRoot
            let reading = try await load(sessionId: sessionId, dataRoot: dataRoot)
            guard case .receipt(var receipt) = reading else { return reading }
            let selection = await providers.sessionSelection(sessionId)
            guard let choice = selection.choice else {
                if let issue = selection.error { return .unavailable(NativeAppSecretRedactor.redactText(issue)) }
                return reading
            }
            receipt.nativeWindowTokens = ProviderRouting.verifiedContextLength(
                forModel: choice.model, providerID: choice.provider, dataRoot: dataRoot)
            receipt.windowTokens = receipt.nativeWindowTokens
            receipt.windowModelName = FirstPartyModelCatalog.descriptor(for: choice.model, providerID: choice.provider, dataRoot: dataRoot)?.name
                ?? choice.model
            return .receipt(receipt)
        } catch {
            return .unavailable(UserFacingError.message(error, action: "read the turn trace"))
        }
    }
}


public enum ComposerContextReceiptPresentation {
    public static func exact(_ count: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal)
    }

    public static func share(_ fraction: Double?) -> String? {
        guard let fraction, fraction.isFinite, fraction >= 0 else { return nil }
        let percent = fraction * 100
        if percent <= 0 { return "0%" }
        if percent < 0.1 { return "<0.1%" }
        if percent < 10 { return String(format: "%.1f%%", percent) }
        guard let whole = Int(exactly: percent.rounded()) else { return nil }
        return "\(whole)%"
    }

    public static func value(_ row: ComposerContextReceiptRow) -> String? {
        if let count = row.tokens { return ContextReceipts.formatTokens(count, approximate: !row.measured) }
        return row.bytes.map { "\(exact($0)) bytes" }
    }

    public static func ranAt(_ date: Date, now: Date = Date()) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }

    public static func total(_ receipt: ComposerContextReceipt) -> (label: String, value: String, share: String?) {
        guard let last = receipt.lastRequestTokens else {
            return ("Assembled", receipt.assembledBytes.map { "\(exact($0)) bytes" } ?? "Size unavailable", nil)
        }
        return ("Last request", exact(last), share(receipt.share(tokens: last)))
    }

    public static func window(_ receipt: ComposerContextReceipt) -> String? {
        guard let window = receipt.windowTokens, window > 0 else { return nil }
        var line = "of your \(exact(window))-token window"
        if let native = receipt.nativeWindowTokens, native != window {
            line += " · \(receipt.windowModelName ?? "the model") allows \(exact(native))"
        }
        if let perToken = receipt.bytesPerToken {
            line += String(format: " · ~ split by size at %.1f B/token", perToken)
        }
        return line
    }

    public static func totalAccessibility(_ receipt: ComposerContextReceipt) -> String {
        let total = total(receipt)
        var parts = [total.label, receipt.lastRequestTokens == nil ? total.value : "\(total.value) tokens"]
        if let share = total.share { parts.append("\(share) of your window") }
        return parts.joined(separator: ", ")
    }

    public static func lines(_ state: ComposerContextReceiptState) -> [(id: String, label: String)] {
        switch state {
        case .waiting: return [("waiting", "Waiting on the last turn's context…")]
        case .noTurn: return [("no-turn", "No turn yet")]
        case .outsideSearch: return [("outside-search", "No accepted turn found in this conversation's searched trace rows.")]
        case .unavailable(let reason): return [("unavailable", reason)]
        case .receipt(let receipt):
            var lines = receipt.rows.map { ($0.id, rowAccessibility($0, share: receipt.share($0))) }
            lines.append(("assembled", totalAccessibility(receipt)))
            if let window = window(receipt) { lines.append(("window", window)) }
            let ran = ranAt(receipt.ranAt)
            lines.append(("ran", receipt.model.map { "\($0) · \(ran)" } ?? ran))
            return lines
        }
    }

    public static func rowAccessibility(
        _ row: ComposerContextReceiptRow,
        share fraction: Double?
    ) -> String {
        var parts = [row.label]
        if let tokens = row.tokens {
            parts.append(row.measured ? "\(exact(tokens)) tokens" : "about \(exact(tokens)) tokens")
        } else if let bytes = row.bytes {
            parts.append("\(exact(bytes)) bytes")
        }
        if let percent = share(fraction) { parts.append("\(percent) of your window") }
        if let detail = row.detail { parts.append(detail) }
        return parts.joined(separator: ", ")
    }
}
