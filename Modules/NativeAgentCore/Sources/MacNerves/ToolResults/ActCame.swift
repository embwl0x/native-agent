import NativeAgentCore
import PersistenceCore
// Blueprint: | `ActCame.swift` | What a call did (`ActDid`: looked, kept the agent's own record, ran, sent, changed) and what it came to (`ActCame`: done, not done or not known, with one sentence when there is something to say), carried with the call as words; the one reader of a receipt saved before a call said either |

public enum ActDid: String, Sendable, CaseIterable {
    case looked, kept, ran, sent, changed

    public static let key = "did"

    public init?(in fields: [String: JSONValue]) {
        if let word = fields[Self.key]?.stringValue { self.init(rawValue: word); return }
        guard fields[ActCame.key]?.stringValue == nil else { return nil }
        if let outcome = fields["outcome"]?.objectValue { self.init(in: outcome); return }
        let reply = ToolResult(.object(fields))
        let landed = reply.effects.map { $0 == .occurred || $0 == .partial }
        switch fields["landedEffect"]?.stringValue {
        case "read"?: self = .looked; return
        case "part"?: self = .ran; return
        case .some: self = .changed; return
        case nil: break
        }
        if fields["read_only"] == .bool(true) || fields["effect"] == .string("read") {
            guard landed == true || reply.outcome == .succeeded, reply.effects != .unknown else { return nil }
            self = landed == true ? .changed : .looked
        } else {
            guard fields["read_only"] == .bool(false) || ["part", "write", "irreversible"].contains(fields["effect"]?.stringValue),
                  landed ?? (fields["execution"] == .string("executed")) else { return nil }
            self = fields["effect"] == .string("part") ? .ran : .changed
        }
    }

    public static func steps(in fields: [String: JSONValue]) -> [[String: JSONValue]] {
        let run = [fields, fields["result"]?.objectValue ?? [:]].first { $0["ability_run"] != nil } ?? fields
        return ((fields["receipts"]?.arrayValue ?? []) + (run["calls"]?.arrayValue ?? [])).compactMap(\.objectValue)
    }

    public static func inOrder(_ receipt: JSONValue) -> [ActDid] {
        guard case .object(let fields) = receipt else { return [] }
        let steps = Self.steps(in: fields)
        return steps.isEmpty ? ActDid(in: fields).map { [$0] } ?? [] : steps.flatMap { inOrder(.object($0)) }
    }
}

public struct ActCame: Sendable, Equatable {
    public enum To: String, Sendable, CaseIterable {
        case done
        case notDone = "not done"
        case unknown = "not known"
    }

    public static let key = "came"

    public let to: To
    public let words: String?

    public init(_ to: To, _ words: String? = nil) {
        self.to = to
        self.words = words
    }

    public init?(in fields: [String: JSONValue]) {
        if let said = Self.said(in: fields) { self = said; return }
        if let outcome = fields["outcome"]?.objectValue { self.init(in: outcome); return }
        guard ["status", "execution", "effects", "ok"].contains(where: { fields[$0] != nil }) else { return nil }
        self.init(ToolResult(.object(fields)))
    }

    static func said(in fields: [String: JSONValue]) -> ActCame? {
        guard let text = fields[key]?.stringValue, let to = To.allCases.first(where: { text == $0.rawValue || text.hasPrefix($0.rawValue + ": ") })
        else { return nil }
        return ActCame(to, text == to.rawValue ? nil : String(text.dropFirst(to.rawValue.count + 2)))
    }

    public init(_ reply: ToolResult, looking: Bool = false) {
        let fields = reply.payload.objectValue ?? [:], owner = fields["result"]?.objectValue ?? [:]
        if let said = Self.said(in: fields) ?? Self.said(in: owner) { self = said; return }
        let words = ChatToolOutcome.explanation(reply.payload) ?? ChatToolOutcome.explanation(.object(owner)) ?? reply.failure
        let ended = looking || fields["read_only"] == .bool(true) || [fields, owner].contains { $0["exit_code"]?.integerValue != nil }
        let unseen = !ended && (reply.effects == .unknown || fields["effects_unknown"] == .bool(true))
        if reply.said("preview") || fields["execution"] == .string("preview") { self.init(.done); return }
        if reply.said("skipped") || fields["execution"] == .string("not_run") || fields["not_run_status"] != nil || reply.isWaitingInteraction {
            self.init(.notDone, words)
            return
        }
        switch reply.recordedActivityVerdict {
        case .waitingOnPermission: self.init(.notDone, words)
        case .underWay: self.init(.done, words ?? "It is under way.")
        case .result(.succeeded):
            if unseen { self.init(.unknown, words) }
            else if reply.effects == .partial { self.init(.notDone, words ?? "Only part of it was done.") }
            else { self.init(.done) }
        case .result(.unknown):
            if looking, reply.said("partial") { self.init(.done, words) }
            else { self.init(reply.effects == .partial || reply.said("partial") ? .notDone : .unknown, words) }
        case .result: self.init(unseen ? .unknown : .notDone, words)
        }
    }

    public var json: JSONValue {
        .string(words.map { to.rawValue + ": " + $0 } ?? to.rawValue)
    }
}
