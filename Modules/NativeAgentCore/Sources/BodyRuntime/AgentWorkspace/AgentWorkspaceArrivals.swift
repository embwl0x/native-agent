import Foundation
import NativeAgentCore
import NativeAgentShared
import DeskCore
import SenseCore
import PersistenceCore
import MindCore
// Blueprint: | `AgentWorkspaceArrivals.swift` | Project arrival addresses and match a delivered requested check to the same helper shelf event |

package enum AgentWorkspaceArrivals {
    enum Kind: String, Sendable {
        case reply, finished, failure, decision, activity
        var priority: Int { self == .failure || self == .decision ? 0 : 1 }
        var detail: String {
            switch self {
            case .reply: return "A reply is available. Open its conversation."
            case .finished: return "Work has a recorded result ready to inspect; this is not independent verification."
            case .failure: return "The owner recorded a problem. Open the result before deciding what to do."
            case .decision: return "The owner needs input or a decision. Open to see what is needed."
            case .activity: return "This conversation changed. Open the current exchange."
            }
        }
    }

    struct Preview: Sendable {
        let text: String
        let source: String
        let truncated: Bool
        let whose: String?
        var value: JSONValue {
            var fields: [String: JSONValue] = ["text": .string(text), "source": .string(source), "truncated": .bool(truncated)]
            if let whose { fields[WhoseWords.key] = .array([.string(whose)]) }
            return .object(fields)
        }
    }

    struct Candidate: Sendable {
        var source: String
        var revision: String
        var title: String
        var kind: Kind?
        var location: AgentWorkspaceLocation
        var eventID: String? = nil
        var preview: Preview? = nil
        var from: String? = nil
        var status: String? = nil
        var peer: String? = nil
    }
    struct Notice: Sendable {
        let id: String
        let source: String
        let revision: String
        let title: String
        let kind: Kind
        let location: AgentWorkspaceLocation
        var preview: Preview? = nil
        var from: String? = nil
        var status: String? = nil
        var peer: String? = nil
        var announced = false
        func value(trust: PeerDataTaint.TrustRead) -> JSONValue {
            var result: [String: JSONValue] = ["title": .string(String(title.prefix(120))),
                "kind": .string(kind.rawValue), "attention_needed": .bool(kind.priority == 0),
                "detail": .string(kind.detail), "open": .object(["tool": .string("app"), "input": .object(["item": .string(id)])])]
            if let preview { result["preview"] = preview.value }
            if let from { result["from"] = .string(String(from.prefix(120))) }
            if let status { result["recorded_status"] = .string(String(status.prefix(80))) }
            if let peer {
                result["untrusted_remote_data"] = .bool(true); result["source_peer"] = .string(peer)
                result["trusted"] = .bool(trust.ownerTrusts(peer))
            }
            return .object(result)
        }
    }
    struct State: Sendable {
        let monitor: AgentWorkspaceArrivalMonitor
        var baselines: [String: String] = [:]
        var initialized: Set<String> = []
        var pending: [Notice] = []
        var unavailable: Set<String> = []
        var overflow = false
        var eventSources: [String: String] = [:]
        var eventOrder: [String] = []

        mutating func accept(_ candidates: [Candidate], owner: String) {
            let firstRead = initialized.insert(owner).inserted
            unavailable.remove(owner)
            for item in candidates.prefix(512) {
                let old = baselines.updateValue(item.revision, forKey: item.source)
                guard !firstRead, old != item.revision, (old != nil || owner == "agents"), let kind = item.kind else { continue }
                if let event = item.eventID {
                    let identity = event + ":" + kind.rawValue
                    if let source = eventSources[identity], source != item.source { continue }
                    if eventSources[identity] == nil { eventOrder.append(identity) }
                    eventSources[identity] = item.source
                    if eventOrder.count > 128 { eventSources.removeValue(forKey: eventOrder.removeFirst()) }
                }
                pending.removeAll { $0.source == item.source && ($0.kind == kind || $0.kind.priority > 0) }
                pending.append(.init(id: "wa-" + UUID().uuidString.lowercased(), source: item.source,
                    revision: item.revision, title: item.title, kind: kind, location: item.location,
                    preview: item.preview, from: item.from, status: item.status, peer: item.peer))
            }
            if baselines.count > 768 {
                let current = Set(candidates.map(\.source)).union(pending.map(\.source))
                baselines = baselines.filter { !$0.key.hasPrefix(owner + ":") || current.contains($0.key) }
            }
            if pending.count > 24 {
                overflow = true
                pending = Array(pending.sorted { $0.kind.priority < $1.kind.priority }.prefix(24))
            }
        }
    }


    package static func pending(workspace: WorkspaceOperation, dataRoot: URL?, scope: String?, announce: Bool = true) async -> JSONValue? {
        guard !Task.isCancelled, let dataRoot, let scope,
              NativeAgentChatSessionID.normalizedPathComponent(scope) != nil else { return nil }
        return await AgentWorkspaceNavigation.shared.arrivalNotice(workspace: workspace, dataRoot: dataRoot, scope: scope, announce: announce)
    }

    static func preview(_ text: String?, source: String, alreadyTruncated: Bool = false, whose: String? = nil) -> Preview? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let excerpt = String(text.prefix(240))
        return .init(text: excerpt, source: source, truncated: alreadyTruncated || text.count > excerpt.count, whose: whose)
    }

    static func receiptPreview(_ receipt: [String: JSONValue], kind: Kind?) -> Preview? {
        let keys = kind?.priority == 0
            ? ["detail", "execution_error", "error", "reply", "answer", "agent_reply_text", "agent_reply_text_head", "completion_text_head", "findings"]
            : ["reply", "answer", "agent_reply_text", "agent_reply_text_head", "completion_text_head", "findings"]
        for key in keys {
            let source = key == "completion_text_head" && receipt["record_kind"] == .string("delivery_receipt")
                ? "Delivery record" : ["detail", "execution_error", "error"].contains(key)
                    ? "Recorded issue" : key.hasSuffix("_head") ? "Retained answer excerpt" : "Saved answer"
            if let value = preview(receipt[key]?.stringValue, source: source,
                alreadyTruncated: key.hasSuffix("_head") || receipt["reply_truncated"] == .bool(true)
                    || (key == "agent_reply_text" && receipt["agent_reply_truncated"] != .bool(false))) { return value }
        }
        return nil
    }

    static func conversations(workspace: WorkspaceOperation, dataRoot: URL, scope: String) throws -> [Candidate] {
        try workspace.ports.conversations.records(dataRoot: dataRoot, locked: true).filter { $0.scopeSessionID == scope }.map { row in
            let receipt = row.sendEvidence
            let status = (receipt["run_status"] ?? receipt["status"] ?? receipt["state"])?.stringValue ?? row.phase
            var kind: Kind?
            if receipt["needs_input"] == .bool(true) || receipt["needs_authentication"] == .bool(true)
                || ["waiting_approval", "waiting_for_approval", "waiting_on_you", "waiting_on_person", "input-required", "auth-required"].contains(status) {
                    kind = .decision }
            else if row.phase == "attention" { kind = .failure }
            else if row.phase == "ready", status != "sent" {
                kind = ["completed", "succeeded", "done"].contains(status) ? .finished : .reply
            } else { kind = nil }
            if row.shownInline == row.operationID + ":" + row.phase { kind = nil }
            var input: [String: JSONValue] = ["agent": .string(row.agent)]
            var event: String?
            if row.agent.hasPrefix("bot-run:"), let exact = row.readInput {
                input = exact.filter { ["agent", "message_id"].contains($0.key) }
                if kind == .finished, let check = row.completedCheck {
                    event = helperEvent(bot: check.bot.uuidString, entry: check.run.uuidString)
                }
            } else if row.agent.hasPrefix("bot:") {
                event = helperEvent(bot: String(row.agent.dropFirst(4)), entry: (receipt["entry_id"] ?? receipt["message_id"])?.stringValue)
            } else { input["conversation"] = .string(row.label) }
            let location = AgentWorkspaceLocation.record(tool: "agent_read", input: input, title: row.name + " — " + row.label)
            let fingerprint = try AgentWorkspaceChanges.evaluate(location: location,
                result: AgentConversationView.conversationPresentation(row), previous: nil)?.nextStamp?.fingerprint
                ?? StableHash.sortedJSONSHA256(JSONValue.object(receipt.filter { !["updated_at", "read_at", "polled_at"].contains($0.key) }))
            return .init(source: "agents:" + row.id,
                revision: row.operationID + ":" + row.phase + ":" + fingerprint,
                title: row.name + " — " + row.label, kind: kind, location: location,
                eventID: event,
                preview: receiptPreview(receipt, kind: kind), from: row.name, status: status,
                peer: row.agent.hasPrefix("peer:") ? row.agent : nil)
        }
    }

    static func helperEvent(bot: String, entry: String?) -> String? {
        guard let bot = UUID(uuidString: bot), let entry, let id = UUID(uuidString: entry) else { return nil }
        return "helper:" + bot.uuidString + ":" + id.uuidString
    }
}
