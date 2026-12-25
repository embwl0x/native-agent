import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `PeerTurnEffectPolicy.swift` | Untrusted peer effects ask; memory retains provenance. |

public enum PeerTurnEffectPolicy {
    public static func requiresPeerApproval(
        _ tool: String,
        input: [String: JSONValue] = [:],
        turn: Turn?
    ) throws -> Bool {
        try PermissionLaw.toolClass(tool, input: input, turn: turn) != .read && !PermissionLaw.voice(tool: tool, input: input, turn: turn)
    }

    public static func normalized(_ tool: String) -> String {
        tool.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: ".", with: "_")
    }

    public static let turnHeaderOpening = FramedReply.turnOpening
    public static func contactMessage(in text: String) -> String? {
        FramedReply.contactMessage(in: text)
    }
    private static let turnHeaderPeerSuffix = ", another agent"

    public static func peerName(inTurnHeader text: String) -> String? {
        let head = String(text.prefix(240))
        guard head.hasPrefix(turnHeaderOpening) else { return nil }
        let rest = head.dropFirst(turnHeaderOpening.count)
        guard let suffix = rest.range(of: turnHeaderPeerSuffix) else { return nil }
        let name = rest[rest.startIndex..<suffix.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    public static func isPeerBridge(surface: String) -> Bool {
        ConversationSurfaceProfile(surface).isAgentBridge
    }

    public static func peerRequester(
        surface: String,
        peerID: String?,
        peerName: String? = nil,
        taintSource: String? = nil
    ) -> String? {
        if let taintSource, !taintSource.isEmpty { return taintSource }
        guard isPeerBridge(surface: surface) else { return nil }
        let name = peerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty { return "\(name) (another agent on the bridge)" }
        guard let peerID, !peerID.isEmpty else { return "another agent" }
        return "another agent (peer \(peerID.prefix(8)))"
    }

    public static func approvalReason(requester: String) -> String {
        let who = requester.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(who.isEmpty ? "Another agent" : who) is not a trusted agent, so this waits for you."
    }

    public static func floorReason(tool: String, input: [String: JSONValue] = [:],
                                   requester: String, quote: String, turn: Turn?) throws -> String {
        let who = requester.trimmingCharacters(in: .whitespacesAndNewlines)
        let said = quote.isEmpty ? nil : "It said: \"\(quote)\""
        let ran = ToolNameAliases.ranCall(tool, input: input)
        let kind = switch try PermissionLaw.toolClass(ran.tool, input: ran.input, turn: turn) {
        case .send: "a send"
        case .destructive: "a delete or something that can't be undone"
        case .read, .write: "a change"
        }
        return SentenceEnd.joined(["\(who.isEmpty ? "Another agent" : who) is not a trusted agent and is steering this.", said,
                                   "This is \(kind), so it waits for you."])
    }

    public struct PeerIdentity: Sendable, Equatable {
        public let id: String?
        public let name: String?

        public init(id: String? = nil, name: String? = nil) {
            self.id = id
            self.name = name
        }

        fileprivate func matches(_ by: String) -> Bool {
            guard let id, !id.isEmpty else { return false }
            if by.hasPrefix("peer:") { return by == "peer:" + id.lowercased() }
            return by == id.lowercased() || by == name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    public static func judgesProvenance(tool: String, input: [String: JSONValue]) -> Bool {
        ["commit_memory", "rewrite_memory"].contains(normalized(ToolNameAliases.ranCall(tool, input: input).tool))
    }

    package static func userMessage(_ input: [String: JSONValue]) -> String? {
        guard input["provenance"]?.trimmedString?.lowercased() == "told",
              let by = input["provenance_by"]?.trimmedString, by.hasPrefix("history:"),
              (input["roots"] ?? .null) == .null, (input["since"] ?? .null) == .null else { return nil }
        return by
    }

    package static let userProof = "For the user, quote their whole message as text with told and provenance_by history:<session>/<id>."

    public static func memoryTellers(
        tool: String, input: [String: JSONValue], peers: [PeerIdentity], readPeerData: Bool, rewriteChangesText: Bool? = nil
    ) throws(ToolFailureError) -> [String]? {
        let ran = ToolNameAliases.ranCall(tool, input: input)
        let action = normalized(ran.tool)
        guard action == "commit_memory" || action == "rewrite_memory" else { return nil }
        let hasRoots = ran.input["roots"] != nil && ran.input["roots"] != .null
        let simple = action == "commit_memory" && !hasRoots
        if simple, userMessage(ran.input) != nil { return nil }
        let rewriteText = action == "rewrite_memory" && (rewriteChangesText ?? (ran.input["text"]?.trimmedString != nil))
        guard (action == "commit_memory" && hasRoots) || (!peers.isEmpty && (simple || hasRoots || rewriteText)) else { return nil }

        func refusal(_ message: String, path: String) -> ToolFailureError {
            ToolFailureError(message, argumentPath: path, effects: .none, code: "memory_teller_steered", status: .refused,
                recovery: .correctArguments)
        }

        let roots: [JSONValue]
        if simple {
            roots = [.object(["how": ran.input["provenance"], "by": ran.input["provenance_by"], "since": ran.input["since"]]
                .compactMapValues { $0 })]
        } else {
            guard case .array(let listed)? = ran.input["roots"], !listed.isEmpty else {
                throw refusal("Use a nonempty roots list, with how and by for each root.", path: "args.roots")
            }
            if action == "commit_memory", ["provenance", "provenance_by", "since"].contains(where: {
                ran.input[$0] != nil && ran.input[$0] != .null
            }) {
                throw refusal("Use roots by itself, or use provenance, provenance_by and since.", path: "args.roots")
            }
            roots = listed
        }

        var tellers: [String] = []
        for (index, root) in roots.enumerated() {
            let path = simple ? "args.provenance_by" : "args.roots[\(index)]"
            let fields = root.objectValue
            let by = fields?["by"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let how = fields?["how"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let since = fields?["since"]
            if how == "told", since == nil || since == .null, by != "user", by != "the user", by != "self", by?.hasPrefix("history:") != true {
                let named = peers.filter { peer in by.map { peer.matches($0) } == true }
                let teller = named.count == 1 ? named.first : named.isEmpty && peers.count == 1 ? peers.first : nil
                if let id = teller?.id {
                    tellers.append("peer:" + id)
                    continue
                }
            }
            let choices = peers.compactMap { $0.id.map { "peer:" + $0 } }.joined(separator: ", ")
            let unattested = readPeerData ? "This Ask's sources attest no peer teller." : "The request's origin attests no peer teller."
            let peer = choices.isEmpty ? unattested : "For a peer, use told without since (\(choices))."
            throw refusal(simple ? peer + " " + userProof : peer, path: path)
        }
        return tellers
    }
}
