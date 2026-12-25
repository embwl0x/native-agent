import MacNerves
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import ProviderRouting

// Blueprint: | `ToolCallCodec.swift` | `ToolCallCodec`; Offered wire grammar; dispatch stays with the loop |

typealias ToolCallCodec = ModelAdmission.ToolWire

extension ToolCallCodec {
    static func admitted(_ turn: Turn) throws -> ToolCallCodec {
        guard let wire = turn.admission?.capabilities?.toolWire else {
            throw ProviderRoutingError.configurationFailed("I couldn’t read this model’s capabilities. Refresh Models in Providers.")
        }
        return wire
    }

    func requestTools(_ schemas: [LLMToolSchema]) -> [LLMToolSchema]? {
        switch self {
        case .native, .nativeAnthropic: schemas.isEmpty ? nil : schemas
        case .textMarkers: nil
        }
    }

    static func assistantMessage(prose: String, calls: [ParsedToolCall], pairedIDs: [String],
                                 markerCodec: TextMarkerCodec?, thoughts: RoundThoughts = .init()) throws -> LLMMessage {
        let uses: [(id: String, block: LLMContentBlock)] = markerCodec == nil ? try zip(calls, pairedIDs).map { call, id in
            (id, .toolUse(id: id, name: call.name, inputJSON: try JSONValue.object(call.input).serializedData(pretty: false)))
        } : []
        return LLMMessage(role: .assistant, content: thoughts.message(prose, uses: uses))
    }

    func replayedCall(id: String, name: String, input: [String: JSONValue]) throws -> LLMMessage {
        let input = Self.modelInput(input)
        guard self == .textMarkers else {
            return try Self.assistantMessage(prose: "", calls: [ParsedToolCall(id: id, name: name, input: input)], pairedIDs: [id], markerCodec: nil)
        }
        let body = try JSONValue.object(input).serialize(pretty: false).replacingOccurrences(of: "</", with: #"<\/"#)
        return .assistantText("""
            <function_calls>
            <tool_use id="\(id)" name="\(name)">\(body)</tool_use>
            </function_calls>
            """)
    }

    func providerMessages(_ messages: [LLMMessage], records: [TurnEngineResult.ToolDispatchRecord]) throws -> [LLMMessage] {
        guard self == .textMarkers else { return messages }
        let names = Dictionary(records.compactMap { record in record.id.map { ($0, record.name) } }, uniquingKeysWith: { first, _ in first })
        return try messages.map { message in
            var carrier = ""
            var index = 0
            for case .toolResult(let id, let content, let isError) in message.content {
                guard let name = names[id] else {
                    throw ToolFailureError("Tool result \(id) has no recorded call; repair its turn before sending it.", effects: .none)
                }
                try TextMarkerCodec.appendResult(index: index, id: id, toolName: name, isError: isError, content: content, to: &carrier)
                index += 1
            }
            guard index > 0 else { return message }
            let remaining = message.content.filter { if case .toolResult = $0 { false } else { true } }
            return LLMMessage(role: message.role, content: [.text(carrier)] + remaining)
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
        let heldStarts = [ToolCallParser.earliestPotentialProtocolMarker(in: pending),
                          ToolCallParser.unfinishedCallLine(in: pending, lineHasProse: lineHasProse),
                          pending.range(of: "NativeAgent tool result #")].compactMap { $0?.lowerBound }
        let split = heldStarts.min() ?? pending.index(pending.endIndex, offsetBy: -Self.markerPrefixTailLength(pending))
        guard split > pending.startIndex else { return "" }
        let safe = String(pending[..<split])
        pending = String(pending[split...])
        let prose = ToolCallParser.stripProtocolDebris(safe, lineHasProse: lineHasProse)
        if let tail = safe.lastIndex(where: \.isNewline) {
            lineHasProse = safe[safe.index(after: tail)...].contains { !$0.isWhitespace }
        } else if !lineHasProse {
            lineHasProse = safe.contains { !$0.isWhitespace }
        }
        return prose
    }

    private static let markerStarts = ToolCallParser.protocolMarkerStarts + ToolCallParser.callAttributeStarts
        + ToolCallParser.toolWrappers.map { $0 + "<tool" } + ["NativeAgent tool result #"]

    private static let markerPrefixes = Set(markerStarts.flatMap { marker in
        marker.indices.map { String(marker[...$0]).lowercased() }
    })
    private static let longestMarker = markerStarts.map(\.count).max() ?? 0

    static func markerPrefixTailLength(_ text: String) -> Int {
        let placeholder = text.range(of: #"(?<!\w)_\w*\z"#, options: .regularExpression)
            .map { text.distance(from: $0.lowerBound, to: text.endIndex) } ?? 0
        let tail = text.suffix(longestMarker)
        for start in tail.indices where markerPrefixes.contains(tail[start...].lowercased()) {
            return max(placeholder, tail.distance(from: start, to: tail.endIndex))
        }
        return placeholder
    }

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
        case .textMarkers:
            try TextMarkerCodec(schemas: schemas, turnActiveTools: [], turn: turn).calls(in: text, recordShims: recordShims)
                .map { call in
                    guard call.undeclaredKeys.isEmpty, !schemas.contains(where: { $0.name == call.name }),
                          try Self.resolvesActionMarker(call.name, schemas: schemas, turn: turn) else { return call }
                    return Self.actionMarkerCall(call, id: call.id)
                }
        }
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
