import MacNerves
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import ProviderRouting

// Blueprint: | `ToolCallCodec.swift` | `ToolCallCodec`; Offered wire grammar; dispatch stays with the loop |

enum ToolCallCodec: Sendable, Equatable {
    case native
    case nativeAnthropic
    /// Text-only transports forward no tool schemas or executable events; capability admission still records their offered contract.
    case none
    /// The marker protocol carries catalog prose in the system prompt and returns one user result message per round.
    case textMarkers

    /// Resolve from the serving provider's declared capability; unknown capability fails admission rather than guessing native tools.
    static func forProvider(_ providerID: String) throws -> ToolCallCodec {
        switch try ProviderToolCapability.checkedWire(providerID: providerID) {
        case .native: return providerID == "anthropic" ? .nativeAnthropic : .native
        case .textMarkers: return .textMarkers
        case .unsupported: return .none
        }
    }

    func requestTools(_ schemas: [LLMToolSchema]) -> [LLMToolSchema]? {
        switch self {
        case .native, .nativeAnthropic, .none: schemas.isEmpty ? nil : schemas
        case .textMarkers: nil
        }
    }

    /// Callers prepare their own prose; call IDs pair the native round by position.
    static func assistantMessage(prose: [LLMContentBlock], calls: [ParsedToolCall], pairedIDs: [String],
                                 markerCodec: TextMarkerCodec?) throws -> LLMMessage {
        let uses: [LLMContentBlock] = markerCodec == nil ? try zip(calls, pairedIDs).map { call, id in
            .toolUse(id: id, name: call.name, inputJSON: try JSONValue.object(call.input).serializedData(pretty: false))
        } : []
        return LLMMessage(role: .assistant, content: prose + uses)
    }

    func replayedCall(id: String, name: String, input: [String: JSONValue]) throws -> LLMMessage {
        let input = Self.modelInput(input)
        guard self == .textMarkers else {
            return try Self.assistantMessage(prose: [], calls: [ParsedToolCall(id: id, name: name, input: input)], pairedIDs: [id], markerCodec: nil)
        }
        let body = try JSONValue.object(input).serialize(pretty: false).replacingOccurrences(of: "</", with: #"<\/"#)
        return .assistantText("""
            <function_calls>
            <tool_use id="\(id)" name="\(name)">\(body)</tool_use>
            </function_calls>
            """)
    }

    /// Marker results share one closed carrier; pixels follow it in their original order.
    private static func resultBlocks(_ blocks: [LLMContentBlock], toolNames: [String],
                                     markerCodec: TextMarkerCodec) throws -> [LLMContentBlock] {
        var carrier = ""
        var images: [LLMContentBlock] = []
        var index = 0
        for block in blocks {
            guard case .toolResult(let id, let content, let isError) = block else {
                images.append(block)
                continue
            }
            try markerCodec.appendResult(index: index, id: id, toolName: toolNames[index], isError: isError,
                                         content: content, to: &carrier)
            index += 1
        }
        if index > 0 { markerCodec.closeRound(&carrier) }
        return (carrier.isEmpty ? [] : [.text(carrier)]) + images
    }

    // Result bodies stay typed until request encoding so every transport shares the same pointer rule.
    func providerMessages(_ messages: [LLMMessage], records: [TurnEngineResult.ToolDispatchRecord],
                          schemas: [LLMToolSchema], turn: Turn) throws -> [LLMMessage] {
        guard self == .textMarkers else { return messages }
        let marker = TextMarkerCodec(schemas: schemas, turnActiveTools: [], turn: turn)
        return try messages.map { message in
            let names = try message.content.compactMap { block -> String? in
                guard case .toolResult(let id, _, _) = block else { return nil }
                guard let record = records.first(where: { $0.id == id }) else {
                    throw ToolFailureError("Tool result \(id) has no recorded call; repair its turn before sending it.", effects: .none)
                }
                return record.name
            }
            guard !names.isEmpty else { return message }
            return LLMMessage(role: message.role, content: try Self.resultBlocks(message.content, toolNames: names, markerCodec: marker))
        }
    }

    func releasableProse(holding pending: inout String, lineHasProse: inout Bool) -> String {
        if ToolCallParser.opensAtProtocolMarker(pending) { return "" }
        var citationTail = ""
        if let start = pending.range(of: "\u{E200}", options: .backwards),
           pending.range(of: "\u{E201}", range: start.upperBound..<pending.endIndex) == nil {
            citationTail = String(pending[start.lowerBound...])
            pending = String(pending[..<start.lowerBound])
        }
        defer { pending += citationTail }
        pending = ChatRichContentParser.visibleText(pending)
        func release(_ safe: String) -> String {
            let prose = ToolCallParser.stripProtocolDebris(safe, lineHasProse: lineHasProse)
            let tail = safe.lastIndex(where: \.isNewline)
            if let tail {
                lineHasProse = safe[safe.index(after: tail)...].contains { !$0.isWhitespace }
            } else if !lineHasProse {
                lineHasProse = safe.contains { !$0.isWhitespace }
            }
            return prose
        }
        let heldStarts = [ToolCallParser.earliestPotentialProtocolMarker(in: pending),
                          ToolCallParser.unfinishedCallAttribute(in: pending, lineHasProse: lineHasProse),
                          pending.range(of: "NativeAgent tool result #")].compactMap { $0 }
        if let marker = heldStarts.min(by: { $0.lowerBound < $1.lowerBound }) {
            let safe = String(pending[..<marker.lowerBound])
            pending = String(pending[marker.lowerBound...])
            return release(safe)
        }
        if self == .textMarkers {
            return release(TextMarkerCodec.releasableProse(holding: &pending))
        }
        let held = Self.markerPrefixTailLength(pending)
        let split = pending.index(pending.endIndex, offsetBy: -held)
        let safe = String(pending[..<split])
        pending = String(pending[split...])
        return release(safe)
    }

    private static let markerStarts = ToolCallParser.protocolMarkerStarts + ToolCallParser.callAttributeStarts
        + ["```", "~~~", "NativeAgent tool result #"]

    static func markerPrefixTailLength(_ text: String) -> Int {
        let placeholder = text.range(of: #"(?<!\w)_\w*\z"#, options: .regularExpression)
            .map { text.distance(from: $0.lowerBound, to: text.endIndex) } ?? 0
        let longest = markerStarts.map(\.count).max() ?? 0
        for length in stride(from: min(longest, text.count), to: 0, by: -1) {
            let tail = text.suffix(length).lowercased()
            if markerStarts.contains(where: { $0.lowercased().hasPrefix(tail) }) { return max(length, placeholder) }
        }
        return placeholder
    }

    /// Hide the marker suffix at round-end because it is call encoding or prose written before any result existed.
    func proseReleasedAtDispatch(_ pending: String, lineHasProse: Bool) -> String {
        self == .textMarkers ? "" : visiblePrefix(in: ToolCallParser.stripToolUseMarkers(pending), lineHasProse: lineHasProse)
    }

    func visiblePrefix(in text: String, lineHasProse: Bool = false) -> String {
        ChatRichContentParser.visibleText(ToolCallParser.visiblePrefix(in: text, lineHasProse: lineHasProse))
    }

    func decode(_ call: LLMStreamToolCall) throws -> ParsedToolCall? {
        guard self == .native || self == .nativeAnthropic else { return nil }
        guard !ToolCallParser.isIgnorableToolName(call.name) else { return nil }
        guard let parsed = try? JSONValue.parse(call.inputJSON),
              case .object(let input) = parsed else {
            throw LLMError.providerError(message: "streamed tool batch contains invalid object arguments")
        }
        return ParsedToolCall(id: call.id, name: call.name, input: input)
    }

    func roundCalls(
        streamed: [ParsedToolCall], text: String, schemas: [LLMToolSchema], recordShims: Bool = true, turn: Turn?
    ) throws -> [ParsedToolCall] {
        let calls: [ParsedToolCall] = switch self {
        case .native, .nativeAnthropic:
            ToolCallParser.executableCalls(streamed)
        case .none:
            []
        case .textMarkers:
            try TextMarkerCodec(schemas: schemas, turnActiveTools: [], turn: turn).calls(in: text, recordShims: recordShims)
                .map { call in
                    guard call.undeclaredKeys.isEmpty, !schemas.contains(where: { $0.name == call.name }),
                          try Self.resolvesActionMarker(call.name, schemas: schemas, turn: turn) else { return call }
                    return Self.actionMarkerCall(call, id: call.id)
                }
        }
        // Private root fields come from the host, never from a model. Action arguments retain their owner's declared vocabulary.
        return calls.map { call in
            var admitted = ParsedToolCall(id: call.id, name: call.name, input: Self.modelInput(call.input),
                invokeRawText: call.invokeRawText.filter { !$0.key.hasPrefix("__") })
            admitted.undeclaredKeys = call.undeclaredKeys.filter { !$0.hasPrefix("__") }
            admitted.declarationFailure = call.declarationFailure
            return admitted
        }
    }

    func nativeMarkupCalls(
        in text: String, schemas: [LLMToolSchema], turn: Turn
    ) throws -> (calls: [ParsedToolCall], violation: ToolCallProtocolViolation?)? {
        guard self == .nativeAnthropic, schemas.contains(where: { $0.name == "app" }) else { return nil }
        guard let calls = try ToolCallParser.writtenCalls(text, resolves: { name in
            try name == "app" || Self.resolvesActionMarker(name, schemas: schemas, turn: turn)
        }) else { return nil }
        return (calls.map { Self.actionMarkerCall($0, id: "") }, calls.isEmpty ? .unreadCall : nil)
    }

    static func resolvesActionMarker(_ name: String, schemas: [LLMToolSchema], turn: Turn?) throws -> Bool {
        guard let turn, schemas.contains(where: { $0.name == "app" }) else { return false }
        return try AppActions.action(name, dataRoot: turn.dataRoot, turn: turn) != nil
    }

    private static func actionMarkerCall(_ call: ParsedToolCall, id: String) -> ParsedToolCall {
        let input = modelInput(call.input)
        let door = call.name == "app" || input["action"] == .string(call.name) ? input : ["action": .string(call.name), "args": .object(input)]
        return ParsedToolCall(id: id, name: "app", input: door)
    }

    private static func modelInput(_ input: [String: JSONValue]) -> [String: JSONValue] {
        var input = input.filter { !$0.key.hasPrefix("__") }
        if case .array(let entries)? = input["actions"] {
            input["actions"] = .array(entries.map { entry in
                guard case .object(let fields) = entry else { return entry }
                return .object(modelInput(fields))
            })
        }
        return input
    }
}
