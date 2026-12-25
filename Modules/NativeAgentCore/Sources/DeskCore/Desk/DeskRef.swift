import NativeAgentShared
import NativeAgentCore
import SenseCore
import Foundation
import PersistenceCore
// Blueprint: | `DeskRef.swift` | Stable Desk references and their persisted tagged-union identity |


public enum DeskRefKind: Sendable, Equatable {
    case file(path: String, line: Int?, label: String?)
    case commit(sha: String, repo: String?, label: String?, status: String?)
    case ghIssue(repo: String, number: Int, title: String?, status: String?)
    case ghPr(repo: String, number: Int, title: String?, status: String?, checks: String?)
    case url(url: String, title: String?)
    case agent(name: String, handoffId: String?, sessionId: String?)
    case approval(id: String, status: String?)
    case trace(id: String, kind: String?)
    case note(text: String)
    case step(DeskStep)

    fileprivate enum Tag: String, CaseIterable {
        case file, commit, ghIssue = "gh_issue", ghPr = "gh_pr", url, agent, approval, trace, note, step
    }

    package static let requestTokens = Tag.allCases.filter { $0 != .step }.map(\.rawValue)

    package init(request token: String, fields: [String: JSONValue]) throws {
        guard let tag = Tag(rawValue: token), tag != .step else {
            let allowed = Self.requestTokens.joined(separator: "|")
            throw ToolFailureError("Unknown ref_kind '\(token)' (expected \(allowed)).",
                argumentPath: "$.ref_kind", effects: .none, code: "invalid_input")
        }
        try self.init(tag: tag, fields: fields, request: true)
    }

    fileprivate init(tag: Tag, fields: [String: JSONValue], request: Bool) throws {
        func invalid(_ key: String, _ reason: String) -> ToolFailureError {
            ToolFailureError(reason, argumentPath: "$." + key, effects: .none, code: "invalid_input")
        }
        let requestKeys = ["handoffId": "handoff_id", "sessionId": "session_id", "traceKind": "trace_kind"]
        var remaining = fields
        func string(_ key: String) -> String? {
            let value = remaining.removeValue(forKey: request ? requestKeys[key] ?? key : key)?.stringValue
            return request && value.trimmedNonEmpty == nil ? nil : value
        }
        func requiredString(_ key: String) throws -> String {
            guard let value = string(key) else { throw invalid(key, "\(key) must be a nonempty string.") }
            return value
        }
        func integer(_ key: String) -> Int? {
            guard request else { return jsonInt(fields, key) }
            return remaining.removeValue(forKey: key)?.exactIntegerValue
        }
        func number() throws -> Int {
            guard let value = integer("number") else { throw invalid("number", "desk_add_ref: number is required") }
            return value
        }
        switch tag {
        case .file: self = .file(path: try requiredString("path"), line: integer("line"), label: string("label"))
        case .commit: self = .commit(sha: try requiredString("sha"), repo: string("repo"), label: string("label"), status: string("status"))
        case .ghIssue: self = .ghIssue(repo: try requiredString("repo"), number: try number(), title: string("title"), status: string("status"))
        case .ghPr:
            self = .ghPr(repo: try requiredString("repo"), number: try number(), title: string("title"), status: string("status"), checks: string("checks"))
        case .url:
            let url = try requiredString("url")
            let made = request ? DeskThing.madeRef(url) : nil
            self = .url(url: made.map { DeskPiece.scheme + $0 } ?? url, title: string("title"))
        case .agent: self = .agent(name: try requiredString("name"), handoffId: string("handoffId"), sessionId: string("sessionId"))
        case .approval: self = .approval(id: try requiredString("id"), status: string("status"))
        case .trace: self = .trace(id: try requiredString("id"), kind: string("traceKind"))
        case .note: self = .note(text: try requiredString("text"))
        case .step:
            guard let step = DeskStep(fields: fields) else { throw invalid("kind", "Unreadable saved Desk step.") }
            self = .step(step)
        }
        if request, let extra = remaining.keys.sorted().first {
            throw invalid(extra, "desk_add_ref: \(extra) does not apply to a \(tag.rawValue) reference.")
        }
    }

    public var token: String { tag.rawValue }

    private var tag: Tag {
        switch self {
        case .file: return .file
        case .commit: return .commit
        case .ghIssue: return .ghIssue
        case .ghPr: return .ghPr
        case .url: return .url
        case .agent: return .agent
        case .approval: return .approval
        case .trace: return .trace
        case .note: return .note
        case .step: return .step
        }
    }

    public var priority: Int {
        switch self {
        case .ghPr: return 0
        case .ghIssue: return 1
        case .file: return 2
        case .commit: return 3
        case .url: return 4
        case .agent: return 5
        case .approval: return 6
        case .trace: return 7
        case .note: return 8
        case .step: return 9
        }
    }
}

public enum DeskPiece {
    public static let scheme = "make:"

    public static func makeRef(address: String) -> String? {
        guard address.hasPrefix(scheme) else { return nil }
        let ref = String(address.dropFirst(scheme.count))
        return ref.isEmpty || ref == BoardDocument.tableRef ? nil : ref
    }

    public static func makeRef(_ ref: DeskRef) -> String? {
        guard case .url(let url, _) = ref.kind else { return nil }
        return makeRef(address: url)
    }

    public static func onTable(_ state: DeskState) -> [(item: DeskItem, ref: DeskRef)] {
        state.items.flatMap { item in refsOnTable(for: item).map { (item: item, ref: $0) } }
    }

    package static func refsOnTable(for item: DeskItem) -> [DeskRef] {
        guard DeskState.isBoardItem(item), !item.status.isTerminal else { return [] }
        return item.refs.filter { makeRef($0) != nil }
    }
}

public struct DeskRef: Sendable, Equatable {
    public var refId: String
    public var kind: DeskRefKind

    public init(refId: String = DeskClock.newRefId(), kind: DeskRefKind) {
        self.refId = refId
        self.kind = kind
    }

    public var priority: Int { kind.priority }

    public func toJSON() -> JSONValue {
        var obj: [String: JSONValue] = [
            "kind": .string(kind.token),
            "refId": .string(refId),
        ]
        func putInt(_ k: String, _ v: Int?) { if let v { obj[k] = .int(Int64(v)) } }
        switch kind {
        case let .file(path, line, label):
            obj["path"] = .string(path); putInt("line", line); DeskJSON.put(("label", label), in: &obj)
        case let .commit(sha, repo, label, status):
            obj["sha"] = .string(sha); DeskJSON.put(("repo", repo), ("label", label), ("status", status), in: &obj)
        case let .ghIssue(repo, number, title, status):
            obj["repo"] = .string(repo); obj["number"] = .int(Int64(number)); DeskJSON.put(("title", title), ("status", status), in: &obj)
        case let .ghPr(repo, number, title, status, checks):
            obj["repo"] = .string(repo); obj["number"] = .int(Int64(number))
            DeskJSON.put(("title", title), ("status", status), ("checks", checks), in: &obj)
        case let .url(url, title):
            obj["url"] = .string(url); DeskJSON.put(("title", title), in: &obj)
        case let .agent(name, handoffId, sessionId):
            obj["name"] = .string(name); DeskJSON.put(("handoffId", handoffId), ("sessionId", sessionId), in: &obj)
        case let .approval(id, status):
            obj["id"] = .string(id); DeskJSON.put(("status", status), in: &obj)
        case let .trace(id, kind):
            obj["id"] = .string(id); DeskJSON.put(("traceKind", kind), in: &obj)
        case let .note(text):
            obj["text"] = .string(text)
        case let .step(step):
            obj.merge(step.fields) { _, new in new }
        }
        return .object(obj)
    }

    public static func fromJSON(_ saved: JSONValue) -> DeskRef? {
        let value = DeskAim.reworded(saved)
        guard case .object(let obj) = value, let token = obj["kind"]?.stringValue,
              let tag = DeskRefKind.Tag(rawValue: token),
              let refId = obj["refId"]?.stringValue, !refId.isEmpty,
              let kind = try? DeskRefKind(tag: tag, fields: obj, request: false) else { return nil }
        let ref = DeskRef(refId: refId, kind: kind)
        guard ref.toJSON() == value else { return nil }
        return ref
    }
}
