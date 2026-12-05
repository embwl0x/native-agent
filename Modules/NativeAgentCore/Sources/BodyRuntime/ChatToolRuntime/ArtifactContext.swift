import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MacNerves
// Blueprint: | `ArtifactContext.swift` | Score and project historical artifact evidence |

enum ArtifactContext {
    struct Candidate {
        var score: Int
        var timestamp: String
        var tie: String
        var value: JSONValue
    }

    static func object(_ value: JSONValue?) -> [String: JSONValue] {
        if case .object(let object)? = value { return object }
        if let text = value?.stringValue, text.utf8.count <= 128 * 1024,
           let parsed = try? JSONValue.parse(Data(text.utf8)), case .object(let object) = parsed { return object }
        return [:]
    }

    static func safeText(_ text: String, cap: Int = 800) -> String {
        String(ChatSecretRedactor.redactText(String(text.prefix(cap + 512))).prefix(cap))
    }

    private static func relevance(query: String, topic: WorkContextQuery, name: String, context: String, locator: String?) -> (score: Int, basis: JSONValue)? {
        // A filename is meaningful; its generic repository/root directories are not evidence of what the file is about. Explicit path queries may still match
        // the full recorded locator.
        let filename = locator.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        let title = name.contains("/") ? filename : "\(name) \(filename)"
        let explicitLocator = query.contains("/") ? (locator ?? "") : ""
        let namedTerms = topic.matchedTerms(title)
        let contextTerms = topic.matchedTerms(context)
        let locatorTerms = topic.matchedTerms(explicitLocator)
        let matched = topic.terms.filter { namedTerms.contains($0) || contextTerms.contains($0) || locatorTerms.contains($0) }
        guard !matched.isEmpty else { return nil }
        let complete = matched.count == topic.terms.count
        return ((complete ? 1_000 : 0) + matched.count * 20 + namedTerms.count * 8, .object([
            "matched_terms": .array(matched.map { .string(safeText($0, cap: 500)) }),
            "missing_terms": .array(topic.terms.filter { !matched.contains($0) }.map { .string(safeText($0, cap: 500)) }),
            "filename_or_label_terms": .array(namedTerms.map { .string(safeText($0, cap: 500)) }),
            "topic_coverage": .string(complete ? "full" : "partial"),
            "basis": .string(query.contains("/") ? "recorded_name_locator_and_context" : "recorded_name_and_nearby_context; directory names excluded"),
        ]))
    }

    private static func locator(_ raw: String, dataRoot: URL, turn: Turn) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 4096, !text.contains("\n"),
              ChatSecretRedactor.redactText(text) == text else { return nil }
        if let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            // Signed/credential-bearing URLs remain in canonical history, never promoted into convenient reusable artifact handles.
            guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
            return text
        }
        let url: URL
        if text.hasPrefix("file://"), let parsed = URL(string: text), parsed.isFileURL { url = parsed }
        else if text.hasPrefix("/") { url = URL(fileURLWithPath: text) }
        else {
            // Preserve a recorded relative reference without guessing its working directory or turning it into an executable read action.
            guard !text.contains(":"), !text.hasPrefix("~"),
                  !text.split(separator: "/").contains(".."),
                  text.contains("/") || !(text as NSString).pathExtension.isEmpty else { return nil }
            for base in [dataRoot, dataRoot.deletingLastPathComponent()] {
                if connectorPathIsSensitiveData(base.appendingPathComponent(text), dataRoot: dataRoot, turn: turn) { return nil }
            }
            return text
        }
        guard !connectorPathIsSensitiveData(url, dataRoot: dataRoot, turn: turn) else { return nil }
        return url.path
    }

    private static func metadata(_ message: HistoryChatMessage) -> [String: JSONValue] {
        object(object(message.extras)["metadata"])
    }

    private static func evidence(_ message: HistoryChatMessage, sessionID: String, dataRoot: URL) -> JSONValue {
        let row = object(message.extras)
        let display = SwiftToolDispatcher.chatHistoryDisplayEvidence(
            message.role == "tool" ? "Retained call receipt; open source for details." : safeText(message.content),
            role: message.role, row: row)
        var value: [String: JSONValue] = [
            "session_id": .string(sessionID), "role": .string(message.role),
            "timestamp": .string(message.timestamp), "excerpt": .string(safeText(display)),
        ]
        value.merge(SwiftToolDispatcher.historyEvidence(SwiftToolDispatcher.persistedHistoryPeer(role: message.role, row: row),
                                                        words: display, dataRoot: dataRoot)) { _, new in new }
        if let id = row["id"]?.stringValue, !id.isEmpty {
            value["message_id"] = .string(id)
            value["read"] = .object(["tool": .string("read_chat_message"), "arguments": .object([
                "message_id": .string(id), "session_id": .string(sessionID),
            ])])
        }
        return .object(value)
    }

    static func chatCandidates(_ messages: [HistoryChatMessage], sessionID: String, query: String, topic: WorkContextQuery,
                               sampled: Bool, dataRoot: URL, turn: Turn, seenMessages: inout Set<String>) -> [Candidate] {
        var candidates: [Candidate] = []
        for (index, message) in messages.enumerated() {
            let meta = metadata(message)
            var refs: [[String: JSONValue]] = []
            if case .array(let attachments)? = meta["attachments"] {
                refs += attachments.prefix(20).map { object($0) }
            }
            if message.role == "tool" {
                let row = object(message.extras)
                let tool = ToolNameAliases.shown(meta["toolName"]?.stringValue ?? "unknown",
                                                 inputJSON: meta["inputJSON"]?.stringValue).name
                let raw = meta["resultSummary"]?.stringValue ?? message.content
                if raw.utf8.count <= 128 * 1024 {
                    let safe = ChatToolJSONRedaction.redactedResultJSON(tool: tool, json: raw, turn: turn)
                    refs += receiptReferences(object(.string(ChatSecretRedactor.redactText(safe))))
                }
            }
            guard !refs.isEmpty else { continue }
            guard let identity = message.historyIdentity() else {
                nativeLog("Artifact evidence unavailable in session %@: saved message identity is missing", sessionID)
                continue
            }
            let messageKey = sessionID + ":" + identity
            guard !seenMessages.contains(messageKey) else { continue }
            let before = candidates.count
            // Sampling destroys adjacency: only the exact source is then returned, never unrelated rows labeled neighboring conversation.
            let neighbors = sampled ? [message] : Array(messages[max(0, index - 2)...min(messages.count - 1, index + 2)])
            let surrounding = neighbors.map { evidence($0, sessionID: sessionID, dataRoot: dataRoot) }
            let context = neighbors.filter { $0.role != "tool" }.map { safeText($0.content) }.joined(separator: " ")
            var seen: Set<String> = []
            for ref in refs {
                let rawPath = ref["path"]?.stringValue ?? ref["file_path"]?.stringValue ?? ref["url"]?.stringValue
                let path = rawPath.flatMap { locator($0, dataRoot: dataRoot, turn: turn) }
                if rawPath != nil && path == nil { continue }
                let name = ref["name"]?.stringValue ?? ref["filename"]?.stringValue ?? path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Recorded attachment"
                let id = ref["id"]?.stringValue
                guard path != nil || id != nil, seen.insert(path ?? id ?? name).inserted else { continue }
                guard let match = relevance(query: query, topic: topic, name: name, context: context, locator: path) else { continue }
                var value: [String: JSONValue] = [
                    "name": .string(safeText(name, cap: 250)),
                    "matching": match.basis,
                    "source": .string(message.role == "tool" ? "retained_tool_artifact_reference" : "chat_attachment"),
                    "recorded_at": .string(message.timestamp),
                    "source_message": evidence(message, sessionID: sessionID, dataRoot: dataRoot),
                    "conversation_context": .array(surrounding),
                    "context_is_adjacent": .bool(!sampled),
                    "approval": .string("unresolved; no approval binding inferred"),
                    "current_availability": .string("not_checked"),
                ]
                if let id { value["attachment_id"] = .string(safeText(id, cap: 250)) }
                for key in ["mime", "type", "version", "sha256", "digest", "byteSize", "byte_size"] {
                    switch ref[key] {
                    case .string(let text)?: value["recorded_" + key] = .string(safeText(text, cap: 250))
                    case .int(let n)?: value["recorded_" + key] = .int(n)
                    default: break
                    }
                }
                value["version_evidence"] = .string(["version", "sha256", "digest"].contains { ref[$0] != nil }
                    ? "recorded metadata only; current bytes not compared" : "no immutable version recorded")
                if let path {
                    value["recorded_locator"] = .string(path)
                    if path.hasPrefix("/") {
                        value["open_current_file"] = .object(["tool": .string("read_file"), "arguments": .object(["path": .string(path)])])
                    }
                    if !path.hasPrefix("/"), !path.hasPrefix("http") {
                        value["locator_note"] = .string("""
                            Relative reference; original working directory is not established. Open its source context before resolving it.
                            """)
                    }
                } else { value["availability_note"] = .string("""
                    Attachment identity was recorded without a reusable file path. The source conversation is available; do not invent a path.
                    """) }
                candidates.append(.init(score: match.score, timestamp: message.timestamp, tie: "\(sessionID):\(index):\(path ?? id ?? name)",
                    value: .object(value)))
            }
            if candidates.count > before { seenMessages.insert(messageKey) }
        }
        return candidates
    }

    private static func receiptReferences(_ value: [String: JSONValue], depth: Int = 0) -> [[String: JSONValue]] {
        guard depth <= 3 else { return [] }
        var refs: [[String: JSONValue]] = []
        if value["path"] != nil || value["file_path"] != nil { refs.append(value) }
        for key in ["images", "artifacts", "files", "outputs", "attachments"] {
            if case .array(let values)? = value[key] {
                for child in values.prefix(20) { refs += receiptReferences(object(child), depth: depth + 1) }
            }
        }
        return Array(refs.prefix(20))
    }

    static func deskCandidates(_ items: [DeskItem], query: String, topic: WorkContextQuery, dataRoot: URL, turn: Turn) -> [Candidate] {
        var candidates: [Candidate] = []
        for item in items {
            for ref in item.refs {
                let recorded = object(ref.toJSON())
                guard let raw = recorded["path"]?.stringValue ?? recorded["url"]?.stringValue,
                      let path = locator(raw, dataRoot: dataRoot, turn: turn) else { continue }
                let label = recorded["label"]?.stringValue ?? recorded["title"]?.stringValue ?? path
                guard let match = relevance(query: query, topic: topic, name: label,
                    context: "\(item.title) \(item.summary ?? "")", locator: path) else { continue }
                var value: [String: JSONValue] = [
                    "name": .string(safeText(label, cap: 250)), "recorded_locator": .string(path),
                    "matching": match.basis,
                    "source": .string("live_desk_reference"), "desk_handle": .string(item.handle),
                    "desk_title": .string(safeText(item.title, cap: 250)), "reference_id": .string(ref.refId),
                    "context": .string(safeText(item.summary ?? "")),
                    "desk_updated_at": .string(item.updatedAt),
                    "approval": .string("unresolved; sharing a Desk item with an approval does not bind that approval to this file"),
                    "current_availability": .string("not_checked"),
                    "version_evidence": .string("no immutable version recorded on this reference"),
                    "read_context": .object(["tool": .string("desk_read"), "arguments": .object(["handle": .string(item.handle)])]),
                ]
                if path.hasPrefix("/") {
                    value["open_current_file"] = .object(["tool": .string("read_file"), "arguments": .object(["path": .string(path)])])
                } else if !path.hasPrefix("http") {
                    value["locator_note"] = .string("""
                        Relative reference; original working directory is not established. Open its source context before resolving it.
                        """)
                }
                candidates.append(.init(score: match.score, timestamp: item.updatedAt, tie: item.handle + ref.refId, value: .object(value)))
            }
        }
        return candidates
    }
}
