import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MacNerves
// Blueprint: | `ArtifactContext.swift` | Score and project historical artifact evidence |

enum ArtifactContext {
    struct Candidate: Sendable {
        var score: Double
        var timestamp: String
        var tie: String
        var value: RecordedArtifact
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

    private static func relevance(query: String, topic: WorkContextQuery, name: String, context: String, locator: String?) -> (score: Double, basis: RecordedArtifact.Match)? {
        if query.isEmpty { return (0, .init(matchedTerms: [], missingTerms: [], filenameOrLabelTerms: [], topicCoverage: "none", basis: "kind")) }
        let filename = locator.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        let title = name.contains("/") ? filename : "\(name) \(filename)"
        let explicitLocator = query.contains("/") ? (locator ?? "") : ""
        let namedTerms = topic.matchedTerms(title)
        let contextTerms = topic.matchedTerms(context)
        let locatorTerms = topic.matchedTerms(explicitLocator)
        let matched = topic.terms.filter { namedTerms.contains($0) || contextTerms.contains($0) || locatorTerms.contains($0) }
        let covered = topic.weight(of: matched), complete = covered >= WorkContextQuery.named
        guard topic.isTouched(by: matched) else { return nil }
        return ((complete ? 10 : 0) + covered + topic.weight(of: namedTerms) * 0.4, .init(
            matchedTerms: matched.map { safeText($0, cap: 500) },
            missingTerms: topic.terms.filter { !matched.contains($0) }.map { safeText($0, cap: 500) },
            filenameOrLabelTerms: namedTerms.map { safeText($0, cap: 500) }, topicCoverage: complete ? "full" : "partial",
            basis: query.contains("/") ? "recorded_name_locator_and_context" : "recorded_name_and_exchange"))
    }

    private static func locator(_ raw: String, dataRoot: URL, turn: Turn) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 4096, !text.contains("\n"),
              ChatSecretRedactor.redactText(text) == text else { return nil }
        if let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
            return text
        }
        let url: URL
        if text.hasPrefix("file://"), let parsed = URL(string: text), parsed.isFileURL { url = parsed }
        else if text.hasPrefix("/") { url = URL(fileURLWithPath: text) }
        else {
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

    static func references(in metadata: [String: JSONValue], result: (tool: String, content: String, catalog: [String: AppActionBinding])? = nil) -> [[String: JSONValue]] {
        var refs: [[String: JSONValue]] = []
        let fields: Set<String> = ["id", "name", "filename", "path", "file_path", "url", "mime", "type", "version",
                                   "sha256", "digest", "byteSize", "byte_size"]
        func collect(_ ref: [String: JSONValue], direct: Bool = false) {
            if ref["path"] != nil || ref["file_path"] != nil || direct && (ref["id"] != nil || ref["url"] != nil) {
                refs.append(ref.filter { fields.contains($0.key) && ($0.value.stringValue != nil || $0.value.strictInt != nil) })
            }
            for key in ["images", "artifacts", "files", "outputs", "attachments"] {
                for child in ref[key]?.arrayValue ?? [] { collect(object(child), direct: true) }
            }
        }
        for key in ["attachments", "shown", "generatedImages", "outputFiles"] {
            for ref in metadata[key]?.arrayValue ?? [] { collect(object(ref), direct: true) }
        }
        if let result, result.tool != "artifact.find" && result.tool != "artifact_find" {
            let summary = metadata["resultSummary"] ?? .string(result.content)
            let saved: [JSONValue?] = [summary, metadata["resultBody"], metadata["receiptEvidence"]]
            for value in saved.compactMap({ $0 }) {
                guard let raw = value.stringValue ?? (try? value.serialize(pretty: false)), raw.utf8.count <= 128 * 1024 else { continue }
                let safe = ChatToolJSONRedaction.redactedResultJSON(tool: result.tool, json: raw, turn: nil, catalog: result.catalog)
                let receipt = object(.string(ChatSecretRedactor.redactText(safe)))
                collect(object(ToolResult.stepAnswer(.object(receipt))))
            }
        }
        return refs
    }

    struct File {
        let name: String
        let path: String?
        let id: String?
        let ref: [String: JSONValue]

        var opener: DoorRead? { path.flatMap { RecordedArtifact.opener($0) } }
    }

    static func files(_ row: ChatHistorySearchRow, dataRoot: URL, turn: Turn) -> [File] {
        var seen: Set<String> = []
        return row.refs.compactMap { ref in
            let raw = ref["path"]?.nonblankString ?? ref["file_path"]?.nonblankString ?? ref["url"]?.nonblankString
            let path = raw.flatMap { locator($0, dataRoot: dataRoot, turn: turn) }
            if raw != nil && path == nil { return nil }
            let id = ref["id"]?.nonblankString
            guard let key = path ?? id, seen.insert(key).inserted else { return nil }
            let name = ref["name"]?.stringValue ?? ref["filename"]?.stringValue
                ?? path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Recorded attachment"
            return File(name: safeText(name, cap: 250), path: path, id: id.map { safeText($0, cap: 250) }, ref: ref)
        }
    }

    private static func evidence(_ row: ChatHistorySearchRow, sessionID: String, dataRoot: URL) -> NearbyMessage {
        let display = safeText(row.act ?? row.displayPrefix + row.searchable, cap: 240)
        var value = NearbyMessage(messageID: row.messageId, sessionID: sessionID, role: row.role ?? "unknown", timestamp: row.timestamp,
                                  preview: display, readLocator: row.messageId.map { DoorRead.message($0, session: sessionID) })
        value.hear(ToolDispatcher.heardFrom(row.peer, whose: row.whose, words: display, dataRoot: dataRoot))
        return value
    }

    static func chatCandidates(_ picture: HistoryPicture, file: URL, sessionID: String, query: String, topic: WorkContextQuery,
                               dataRoot: URL, turn: Turn, current: Bool, seenMessages: inout Set<String>, malformed: inout Int) throws -> [Candidate] {
        guard let manifest = picture.read[file] else { return [] }
        let links = HistoryExchange(manifest)
        let sources = try picture.artifactLines(in: manifest)
        var candidates: [Candidate] = []
        for group in links.groups {
            try Task.checkCancellation()
            let spoken = group.lines.compactMap { number -> SaidLines.Line? in
                guard let place = picture.said.place(of: number) else { return nil }
                let line = picture.said.lines[place]
                if !line.isMessage {
                    if !line.isBlank { malformed += 1 }
                    return nil
                }
                return ["user", "assistant"].contains(line.role) ? line : nil
            }
            for number in group.lines {
                guard let peer = sources[number] else { continue }
                let allowed = query.isEmpty ? [] : spoken.filter { $0.peer == nil || $0.peer == peer }.map(\.number)
                let rows = try picture.rows(allowed + [number], receipts: false)
                guard let row = rows[number], !row.isDamaged, let identity = row.messageId,
                      seenMessages.insert(sessionID + "\u{1F}" + identity).inserted else { continue }
                if current, let tool = row.tool, ActThings.finders.contains(tool) || tool == "artifact.find" { continue }
                let words = allowed.compactMap { rows[$0] }
                let context = words.map { ChatSecretRedactor.redactText($0.searchable) }.joined(separator: " ")
                for item in files(row, dataRoot: dataRoot, turn: turn) {
                    guard let match = relevance(query: query, topic: topic, name: item.name, context: context, locator: item.path) else { continue }
                    let ref = item.ref
                    func recorded(_ key: String) -> String? {
                        switch ref[key] {
                        case .string(let text)?: safeText(text, cap: 250)
                        case .int(let number)?: String(number)
                        default: nil
                        }
                    }
                    let timestamp = row.timestamp ?? ""
                    var value = RecordedArtifact(name: item.name, recordedLocator: item.path,
                        source: row.isToolRow ? "retained_tool_artifact_reference" : "chat_attachment", recordedAt: timestamp,
                        versionEvidence: ["version", "sha256", "digest"].contains { ref[$0] != nil }
                            ? "recorded metadata only; current bytes not compared" : "no immutable version recorded",
                        approval: "unresolved", matching: match.basis)
                    value.sourceMessage = evidence(row, sessionID: sessionID, dataRoot: dataRoot)
                    if current {
                        value.sourceMessage?.author = row.author
                        candidates.append(.init(score: match.score, timestamp: timestamp, tie: identity, value: value))
                        continue
                    }
                    let paired = [words.first(where: { $0.role == "user" }), group.answer.flatMap { rows[$0] }]
                    value.conversationContext = paired.compactMap { other in
                        guard let other, other.messageId != identity else { return nil }
                        return evidence(other, sessionID: sessionID, dataRoot: dataRoot)
                    }
                    value.incomplete = group.incomplete == true ? true : nil
                    value.attachmentID = item.id
                    (value.recordedMime, value.recordedType, value.recordedVersion) = (recorded("mime"), recorded("type"), recorded("version"))
                    (value.recordedSha256, value.recordedDigest) = (recorded("sha256"), recorded("digest"))
                    value.recordedByteSize = (ref["byteSize"] ?? ref["byte_size"])?.strictInt
                    if let path = item.path { value.locate(path) }
                    else { value.availabilityNote = "Only the attachment identity was recorded." }
                    candidates.append(.init(score: match.score, timestamp: timestamp, tie: "\(sessionID):\(identity):\(item.path ?? item.id ?? item.name)",
                        value: value))
                }
            }
        }
        return candidates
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
                var value = RecordedArtifact(name: safeText(label, cap: 250), recordedLocator: path, source: "live_desk_reference",
                    recordedAt: item.updatedAt, versionEvidence: "no immutable version recorded on this reference",
                    approval: "unresolved; sharing a Desk item with an approval does not bind that approval to this file", matching: match.basis)
                (value.deskHandle, value.deskTitle, value.referenceID) = (item.handle, safeText(item.title, cap: 250), ref.refId)
                (value.context, value.readContext) = (safeText(item.summary ?? ""), .desk(item.handle))
                value.locate(path)
                candidates.append(.init(score: match.score, timestamp: item.updatedAt, tie: item.handle + ref.refId, value: value))
            }
        }
        return candidates
    }
}
