import MindCore
import DeskCore
import Foundation
import NativeAgentShared
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+ChatHistoryProjection.swift` | Project persisted messages and explicit receipts |

extension ToolDispatcher {
    static func chatHistorySearchRow(_ line: String, catalog: [String: AppActionBinding]) -> (row: ChatHistorySearchRow, receipt: ChatHistorySearchRow?) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let decoded = SessionHistoryReader.decodeRow(line)
        guard case .object(let obj)? = decoded.value else {
            return (ChatHistorySearchRow(valid: false, identity: trimmed, content: "", searchable: "",
                displayPrefix: "", shape: decoded.value == nil ? 0 : 1), nil)
        }
        guard ContactThread.Line(obj).provenanceFailure == nil else {
            return (ChatHistorySearchRow(valid: false, identity: trimmed, content: "", searchable: "",
                displayPrefix: "", shape: 1), nil)
        }
        let named = obj["id"]?.stringValue?.isEmpty == false
        let savedRole = named ? obj["role"]?.stringValue : nil, savedContent = named ? obj["content"]?.stringValue : nil
        let role = (savedRole ?? "unknown").lowercased()
        let words = role == "tool" ? nil : savedContent
        let timestamp = named ? obj["createdAt"]?.stringValue : nil
        let instant = timestamp.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst)
        let metadata = JSONValue.objectOrEmpty(obj["metadata"])
        let name = metadata["toolName"]?.stringValue
        func project(_ text: String) -> ChatHistorySearchRow {
            let content = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text
            let searchable = ChatHistorySearchRow.searched(content, in: obj["metadata"])
            return ChatHistorySearchRow(
                valid: true,
                identity: obj["id"]?.stringValue ?? trimmed, role: savedRole, runId: obj["runId"]?.stringValue,
                messageId: obj["id"]?.stringValue, timestamp: timestamp, rawContent: words,
                content: content, searchable: searchable,
                instant: role == "tool" ? nil : instant, source: obj["source"]?.stringValue,
                author: persistedHistoryAuthor(role: role, row: obj, metadata: metadata), route: persistedHistoryRoute(row: obj, metadata: metadata),
                peer: role != "tool" ? persistedHistoryPeer(role: role, row: obj, metadata: metadata) : nil,
                tool: name.flatMap { $0.isEmpty ? nil : ToolNameAliases.shown($0, inputJSON: metadata["inputJSON"]?.stringValue).name },
                displayPrefix: chatHistoryDisplayEvidence("", role: role, row: obj, decodedMetadata: metadata),
                shape: savedRole != nil && savedContent != nil ? 2 : 1,
                mechanical: CognitiveMechanicalRowKind.marksMechanicalRow(metadata),
                attribution: metadata["origin"] != nil && metadata["attribution"]?.objectValue?["speaker"]?.objectValue?["owner"] != nil
                    ? nil : metadata["attribution"].flatMap { try? $0.decoded(as: MessageAttribution.self) })
        }
        var row = project(words ?? "")
        row.trace = metadata["turnTraceId"]?.stringValue
        row.refs = ArtifactContext.references(in: metadata, tool: role == "tool" ? row.tool ?? "unknown" : nil,
                                              content: savedContent ?? "", catalog: catalog)
        guard role == "tool" else {
            if let message = try? ChatMessage(row: obj) {
                let visible = TranscriptSearch.document(from: message, ordinal: 0)?.content ?? ""
                row.visible = visible == words ? nil : visible
            } else { row.visible = "" }
            return (row, nil)
        }
        row.whose = ChatTranscriptEvidenceRendering.recordedWords(metadata)
        let evidence = metadata["receiptEvidence"]?.objectValue
        let action = evidence?["action"]?.stringValue ?? row.tool ?? "call"
        let outcome = ChatTranscriptEvidenceRendering.recordedToolStatus(metadata) ?? metadata["resultStatus"]?.stringValue
            ?? evidence?["status"]?.stringValue ?? metadata["resultClass"]?.stringValue ?? "outcome unknown"
        row.act = ArtifactContext.safeText(action, cap: 80) + " · " + ArtifactContext.safeText(outcome, cap: 60)
        var receipt = project(persistedToolReceiptText(row: obj, metadata: metadata, catalog: catalog))
        receipt.instant = instant
        receipt.peer = persistedHistoryPeer(role: role, row: obj, metadata: metadata)
        return (row, receipt)
    }

    static func persistedToolReceiptText(row: [String: JSONValue], metadata: [String: JSONValue], catalog: [String: AppActionBinding]? = nil) -> String {
        func value(_ key: String) -> JSONValue? { metadata[key] }
        func serialized(_ value: JSONValue?) -> String? {
            guard let value, value != .null else { return nil }
            if case .string(let text) = value { return text }
            return try? value.serialize(pretty: false)
        }
        let toolName = serialized(value("toolName")) ?? "unknown"
        var clipped = false
        func bounded(_ text: String, maximum: Int) -> String {
            let redacted = ChatSecretRedactor.redactText(String(text.prefix(maximum + 512)))
            guard text.count > maximum || redacted.count > maximum else { return redacted }
            clipped = true
            return String(redacted.prefix(maximum)) + "\n[receipt field truncated in history projection]"
        }
        var receipt: [String: JSONValue] = ["toolName": .string(bounded(toolName, maximum: 200))]
        if let input = serialized(value("inputJSON")) {
            receipt["inputJSON"] = .string(bounded(
                ChatToolJSONRedaction.injectionRedactedArgJSON(tool: toolName, json: input, turn: nil, catalog: catalog), maximum: 5_000
            ))
        }
        let result = serialized(value("resultSummary"))
            ?? serialized(row["content"]) ?? ""
        let ran = ToolNameAliases.shown(toolName, inputJSON: serialized(value("inputJSON"))).name
        receipt["resultSummary"] = .string(bounded(
            ChatToolJSONRedaction.redactedResultJSON(tool: ran, json: result, turn: nil, catalog: catalog), maximum: 10_000
        ))
        if let body = serialized(value("resultBody")) {
            receipt["resultBody"] = .string(bounded(
                ChatToolJSONRedaction.redactedResultJSON(tool: ran, json: body, turn: nil, catalog: catalog), maximum: 10_000
            ))
        }
        for key in ["resultClass", "resultStatus", "resultReturnedID", "resultEffects", "status", "ok"] {
            guard let stored = value(key) else { continue }
            switch stored {
            case .string(let text): receipt[key] = .string(bounded(text, maximum: 200))
            case .bool: receipt[key] = stored
            default: break
            }
        }
        if value("resultBody") == nil, case .object(var evidence)? = value("receiptEvidence"),
           let encoded = try? JSONValue.object(evidence).serialize(pretty: false), encoded.count <= 6_000,
           let safe = try? JSONValue.parse(Data(ChatSecretRedactor.redactText(encoded).utf8)),
           case .object(let redacted) = safe {
            evidence = redacted
            if let ops = evidence["ops"]?.arrayValue { evidence["ops"] = .array(ops.map(ReceiptSteps.forHistory)) }
            if let status = serialized(value("resultStatus"))
                ?? ChatTranscriptEvidenceRendering.recordedToolStatus(metadata) { evidence["status"] = .string(status) }
            receipt["receiptEvidence"] = .object(ChatTranscriptEvidenceRendering.restoringReceiptBoundaries(evidence))
        }
        if receipt["receiptEvidence"] == nil, let whose = value("receiptEvidence")?.objectValue?[WhoseWords.key] {
            receipt["receiptEvidence"] = .object([WhoseWords.key: whose])
        }
        receipt["evidence_type"] = .string("persisted_tool_receipt")
        receipt["receipt_projection_truncated"] = .bool(clipped)
        return (try? JSONValue.object(receipt).serialize(pretty: false)) ?? "[unreadable persisted call receipt]"
    }

    package static func chatHistoryDisplayEvidence(
        _ content: String, role: String, row: [String: JSONValue], decodedMetadata: [String: JSONValue]? = nil
    ) -> String {
        let metadata: [String: JSONValue]?
        if case .object(let value)? = row["metadata"] { metadata = value }
        else { metadata = nil }
        return ChatTranscriptEvidenceRendering.displayContent(
            content,
            originLabel: role == "user"
                ? ChatTranscriptEvidenceRendering.recordedOriginLabel(row, role: role, metadata: decodedMetadata,
                    names: ChatTranscriptEvidenceRendering.contactNames(dataRoot: PersistenceCore.defaultDataRoot())) : nil,
            incompleteReplyLabel: role == "assistant"
                ? ChatTranscriptEvidenceRendering.recordedIncompleteReplyLabel(extras: row, metadata: metadata) : nil
        )
    }

    package static func persistedHistoryPeer(role: String, row: [String: JSONValue], metadata: [String: JSONValue]? = nil) -> String? {
        let principals = role.lowercased() == "tool"
            ? toolReceiptSources(metadata: metadata ?? JSONValue.objectOrEmpty(row["metadata"]))
            : ContactThread.Line(row, role: role.lowercased(), metadata: metadata).speakers
        var seen: Set<String> = []
        let unique = principals.filter { seen.insert($0).inserted }
        return unique.isEmpty ? nil : unique.joined(separator: "\n")
    }

    package static func persistedHistoryWords(role: String, row: [String: JSONValue]) -> [String] {
        role.lowercased() == "tool" ? ChatTranscriptEvidenceRendering.recordedWords(JSONValue.objectOrEmpty(row["metadata"])) : []
    }

    private static func toolReceiptSources(metadata: [String: JSONValue]) -> [String] {
        let tool = (metadata["toolName"])?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }) ?? ""
        let storedInput = metadata["inputJSON"]
        let input: [String: JSONValue]
        if case .string(let text)? = storedInput,
           let parsed = try? JSONValue.parse(Data(text.utf8)) {
            input = parsed.objectValue ?? [:]
        } else {
            input = (storedInput?.objectValue ?? [:])
        }
        for key in ["receiptEvidence", "resultSummary", "resultBody", "content", "text"] {
            let stored = metadata[key]
            let result: JSONValue?
            if case .string(let text)? = stored { result = try? JSONValue.parse(Data(text.utf8)) }
            else { result = stored }
            if let result {
                let peers = PeerDataTaintDispatcher.remoteProvenances(in: result)
                if !peers.isEmpty { return peers }
            }
        }
        if let peer = PeerDataTaintDispatcher.routedContact(tool: tool, input: input) { return [peer] }
        if ["agent_message", "agent_read"].contains(ToolNameAliases.ranTool(tool, input: input)) {
            return ["peer:unknown"]
        }
        return []
    }

    static func historyPeerPrincipals(_ peer: String?) -> [String] {
        (peer ?? "").split(separator: "\n").map(String.init)
    }

    static func heardFrom(_ peer: String?, whose: [String] = [], words: String, dataRoot: URL,
                          trust: PeerDataTaint.TrustRead? = nil) -> HeardFrom {
        var heard = HeardFrom()
        if !whose.isEmpty, !words.isEmpty { heard.whose = WhoseWords.shown(whose) }
        let principals = historyPeerPrincipals(peer)
        guard let speaker = principals.first else { return heard }
        let trust = trust ?? PeerTrust.read(principals, dataRoot: dataRoot)
        let attested = principals.map { trust.principal($0) }
        heard.agent = speaker
        heard.untrustedRemoteData = !attested.allSatisfy { trust.ownerTrusts($0) } && !words.isEmpty
        if attested[0] != speaker { heard.agentID = attested[0] }
        if principals.count > 1 { heard.steeredBy = Array(principals.dropFirst()) }
        return heard
    }

    private static func persistedHistoryRoute(row: [String: JSONValue], metadata: [String: JSONValue]) -> String? {
        let origin = (metadata["origin"]?.objectValue ?? [:])
        let source = row["source"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 })
        return origin["surface"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 })
            ?? (source?.hasSuffix("-bridge") == true ? source : nil)
            ?? TurnEnvelope.fromPersistedMetadata(metadata["envelope"])?.surface
            ?? source
    }

    package static let ownerAuthor = "owner"

    package static func persistedHistoryAuthor(role: String, row: [String: JSONValue], metadata: [String: JSONValue]? = nil) -> String? {
        guard role == "user" else { return nil }
        let metadata = metadata ?? JSONValue.objectOrEmpty(row["metadata"])
        let origin = (metadata["origin"]?.objectValue ?? [:])
        let envelope = TurnEnvelope.fromPersistedMetadata(metadata["envelope"])
        let route = (persistedHistoryRoute(row: row, metadata: metadata) ?? "").lowercased()
        if route == "bridge" || route.hasSuffix("-bridge") || envelope?.agent != nil {
            if origin["authored"] == .string("human") { return "human via bridge" }
            return origin["agent"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }) ?? envelope?.agent ?? "unknown agent"
        }
        if metadata["mechanicalKind"] != nil { return "automated" }
        if ["app", "chat", "ios"].contains(route), origin.isEmpty { return ownerAuthor }
        return envelope?.verifiedUserId ?? "unknown"
    }
}
