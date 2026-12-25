import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `AnthropicOAuthTransport+RequestBody.swift` | `AnthropicOAuthTransport`, `ephemeralCacheControl`, `currentTurnUserIndex`; the previous-history marker on the last sealed exchange |

extension AnthropicOAuthTransport {
    public static let textToolProtocolHeader =
        "NativeAgent call protocol (text form):"

    private static let claudeCodeIdentity =
        "You are Claude Code, Anthropic's official CLI for Claude."



    static var ephemeralCacheControl: [String: Any] { ["type": "ephemeral", "ttl": "1h"] }

    static func markStandingMemories(_ body: inout [String: Any], call: LLMCall) throws {
        guard call.memoryPolicyScope == .interpretation, var messages = body["messages"] as? [[String: Any]], messages.count == 1,
              let blocks = messages[0]["content"] as? [WireBody.Block], blocks.count == 1,
              let text = blocks[0].text,
              let standing = EvidenceFrame.leading([EvidenceFrame.standingMemories, EvidenceFrame.openMoments], in: text), standing.filled,
              case let markers = cacheMarkers(in: body), markers.count < 4, markers.allSatisfy({ $0.ttl == "1h" }) else { return }
        var first = try WireBody.Block(["type": "text", "text": String(text[..<standing.end])])
        first.control = ephemeralCacheControl
        messages[0]["content"] = [first, try WireBody.Block(["type": "text", "text": String(text[standing.end...])])]
        body["messages"] = messages
    }

    static var turnCacheControl: [String: Any] { ["type": "ephemeral", "ttl": "5m"] }

    static func currentTurnUserIndex(_ messages: [LLMMessage], call: LLMCall) -> Int? {
        if let bound = call.currentUserIndex,
           messages.indices.contains(bound),
           messages[bound].role == .user {
            return bound
        }
        return nil
    }

    static func addConversationCacheControls(
        _ messages: inout [[String: Any]],
        previousBoundaryIndex: Int?,
        currentBoundaryIndex: Int?
    ) {
        func mark(_ index: Int, _ control: [String: Any]) {
            guard messages.indices.contains(index),
                  messages[index]["role"] as? String != "system",
                  var content = messages[index]["content"] as? [WireBody.Block],
                  let at = content.indices.last
            else { return }
            content[at].control = control
            messages[index]["content"] = content
        }
        if let previousBoundaryIndex,
           previousBoundaryIndex != currentBoundaryIndex {
            mark(previousBoundaryIndex, ephemeralCacheControl)
        }
        if let currentBoundaryIndex {
            mark(currentBoundaryIndex, turnCacheControl)
        }
    }

    static func cacheConversationPrefix(
        _ body: inout [String: Any], sourceMessages: [LLMMessage],
        wireSourceIndices: [Int], usesPrefixShape: @autoclosure () -> Bool, call: LLMCall
    ) {
        guard call.memoryPolicyScope == nil, usesPrefixShape() || call.withinTurnReuse,
              var wire = body["messages"] as? [[String: Any]],
              wire.count == wireSourceIndices.count else { return }
        let markers = cacheMarkers(in: body)
        let slots = 4 - markers.count
        guard slots > 0 else { return }
        let eligible = wire.indices.filter {
            wire[$0]["role"] as? String != "system"
                && (wire[$0]["content"] as? [WireBody.Block])?.isEmpty == false
        }
        guard let current = eligible.last else { return }
        let previous: Int?
        if let user = currentTurnUserIndex(sourceMessages, call: call) {
            previous = eligible.last { index in
                let source = wireSourceIndices[index]
                return sourceMessages.indices.contains(source) && source < min(user, call.sealedMessageCount ?? user)
                    && sourceMessages[source].role == .assistant
            }
        } else {
            previous = call.withinTurnReuse && wire.count >= 3
                ? eligible.last(where: { $0 <= wire.count - 3 }) : nil
        }
        addConversationCacheControls(&wire, previousBoundaryIndex: slots >= 2 ? previous : nil,
            currentBoundaryIndex: current)
        body["messages"] = wire
    }

    static func dumpBodyIfEnabled(_ data: Data, call: String) {
        #if DEBUG
        guard let dir = ProcessInfo.processInfo.environment["NATIVE_AGENT_LLM_BODY_DUMP_DIR"],
              !dir.isEmpty else { return }
        let url = URL(fileURLWithPath: dir)
            .appendingPathComponent("\(call)-\(UUID().uuidString).json")
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            nativeLog("Anthropic body diagnostic write failed: %@", error.localizedDescription)
        }
        #endif
    }

    static func memorySystemBlocks(_ segments: SystemPromptSegments?) throws -> [[String: Any]] {
        guard let segments else {
            throw LLMError.providerError(message: "The memory judgment system policy does not match its cache layout.")
        }
        var blocks: [[String: Any]] = [["type": "text", "text": segments.stable, "cache_control": ephemeralCacheControl]]
        let suffix = segments.dynamicSuffix
        if !suffix.isEmpty { blocks.append(["type": "text", "text": suffix]) }
        return blocks
    }

    private static func makeSystemBlocks(
        _ system: String?,
        segments: SystemPromptSegments?,
        cacheEligible: Bool
    ) -> [[String: Any]] {
        var identity: [String: Any] = ["type": "text", "text": claudeCodeIdentity]
        if segments == nil, cacheEligible { identity["cache_control"] = ephemeralCacheControl }
        var blocks = [identity]
        guard let sys = system, !sys.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return blocks
        }
        if let seg = segments {
            let layout = seg.textBlockLayout
            blocks += layout.texts.enumerated().map { index, text in
                var block: [String: Any] = ["type": "text", "text": text]
                if index == layout.lastStableIndex, cacheEligible {
                    block["cache_control"] = ephemeralCacheControl
                }
                return block
            }
            return blocks
        }
        var block: [String: Any] = ["type": "text", "text": sys]
        if cacheEligible { block["cache_control"] = ephemeralCacheControl }
        blocks.append(block)
        return blocks
    }

    static func cacheMarkers(in body: [String: Any]) -> [LLMCacheMarker] {
        func ttl(_ container: [String: Any]) -> String? {
            guard let cc = container["cache_control"] as? [String: Any] else { return nil }
            return (cc["ttl"] as? String) ?? "5m"
        }
        var out: [LLMCacheMarker] = []
        for (i, tool) in (body["tools"] as? [[String: Any]] ?? []).enumerated() {
            if let t = ttl(tool) { out.append(.init(position: "tools[\(i)]", ttl: t)) }
        }
        for (i, block) in (body["system"] as? [[String: Any]] ?? []).enumerated() {
            if let t = ttl(block) { out.append(.init(position: "system[\(i)]", ttl: t)) }
        }
        for (i, message) in (body["messages"] as? [[String: Any]] ?? []).enumerated() {
            for block in (message["content"] as? [WireBody.Block] ?? []) {
                if let t = block.control?["ttl"] as? String { out.append(.init(position: "messages[\(i)]", ttl: t)) }
            }
        }
        return out
    }

    static func wireRole(_ role: LLMMessage.Role) -> String {
        switch role {
        case .user: return "user"
        case .assistant: return "assistant"
        case .system: return "system"
        }
    }

    static func validatedSystemSegments(
        _ system: String?,
        segments: SystemPromptSegments?
    ) -> SystemPromptSegments? {
        guard let sys = system,
              !sys.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let seg = segments,
              !seg.stable.isEmpty,
              seg.reassembles(into: sys)
        else { return nil }
        return seg
    }

    static func makeMessagesRequestBody(
        messages: [LLMMessage],
        system: String?,
        coercedModel: String,
        maxTokens: Int,
        call: LLMCall,
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) throws -> (body: [String: Any], thread: ReasoningThread) {
        let segments = Self.validatedSystemSegments(system, segments: call.systemSegments)
        let systemBlocks: [[String: Any]]
        if call.memoryPolicyScope != nil {
            let policyBlocks = try Self.memorySystemBlocks(segments)
            systemBlocks = [["type": "text", "text": Self.claudeCodeIdentity]] + policyBlocks
        } else {
            systemBlocks = Self.makeSystemBlocks(system, segments: segments, cacheEligible: call.session != nil)
        }

        let conversation = try AnthropicConversation(messages, system: systemBlocks,
            model: coercedModel, provider: "anthropic_oauth_direct", call: call)
        var body: [String: Any] = [
            "model": coercedModel,
            "max_tokens": maxTokens,
            "messages": conversation.messages,
            "system": systemBlocks,
        ]
        Self.cacheConversationPrefix(&body, sourceMessages: messages,
            wireSourceIndices: conversation.sources, usesPrefixShape: segments != nil, call: call)
        body["stream"] = true
        try FirstPartyExecutionControls.applyAnthropicControls(to: &body, model: coercedModel, call: call,
                                                               providerID: "anthropic_oauth_direct", dataRoot: dataRoot)
        return (body, conversation.thread)
    }

}
