import Foundation
@_exported import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ChatTranscriptEvidenceRendering.swift` | An earlier call in history: the agent's own words for the step, what it asked, what came back (clipped, its full length named) and the receipt's facts; what steered it and whose words it read stay marked |

package enum ChatTranscriptEvidenceRendering {
    static func callName(_ name: String, _ input: [String: JSONValue]) -> String {
        guard name == "app" else { return name }
        if let action = input["action"]?.nonblankString { return "app " + action }
        if input["script"]?.stringValue != nil { return "app script" }
        if input["actions"]?.arrayValue != nil { return "app actions" }
        for key in ["page", "find", "item"] {
            if let text = input[key]?.nonblankString { return "app " + key + "=" + text }
        }
        return name
    }

    static func historicalReceipt(
        content: String,
        metadata: [String: JSONValue]?
    ) -> (text: String, fields: [String: JSONValue]?, work: Work) {
        let name = metadata?["toolName"]?.stringValue ?? "tool"
        let input = metadata?["inputJSON"]?.stringValue.flatMap { try? JSONValue.parse(Data($0.utf8)) }
        let inputNote = input?.objectValue == nil
            ? " Saved arguments unavailable." : ""
        let body = metadata?["resultBody"]?.stringValue
        let raw = body ?? metadata?["resultSummary"]?.stringValue ?? content
        let result = try? JSONValue.parse(Data(raw.utf8))
        let halted = recordedToolStatus(metadata)
        let recordedStatus = halted ?? metadata?["resultStatus"]?.stringValue
        let approvalReason = recordedPendingToolStatus(metadata) == nil ? nil
            : result.flatMap(ChatTranscriptToolMessageKind.pendingApprovalReason(in:))
        let reasonText = approvalReason.map { " · reason: " + ChatSecretRedactor.redactText($0) } ?? ""
        let fallbackStatus = "unknown"
        let retained = metadata?["receiptEvidence"]?.objectValue
        let saved = body == nil ? retained : nil
        let given = input?.objectValue ?? [:]
        var call = retained?["action"]?.stringValue ?? callName(name, given)
        if call == "app", let answer = result?.objectValue {
            if answer["receipts"]?.arrayValue != nil { call = "app actions" }
            else if answer["calls"]?.arrayValue != nil && answer["returned"] != nil { call = "app script" }
        }
        let steps = ReceiptSteps(call: call, input: given, result: result?.objectValue ?? [:], saved: retained ?? [:])
        var fields = saved ?? result.flatMap { receiptEvidence(call: call, result: $0, steps: steps).objectValue }
        var answer = (result?.objectValue ?? [:]).merging(fields ?? [:]) { own, _ in own }
        for (key, source) in [(ActDid.key, ActDid.key), ("status", "resultStatus"), ("effects", "resultEffects")] {
            if let value = metadata?[source] { answer[key] = value }
        }
        let work = Work(call: call, given: given, answer: answer, steps: steps, halted: halted)
        if fields == nil, steps != nil { fields = ["action": .string(call)] }
        if var evidence = fields {
            evidence.merge(asked(name, input: input)) { _, asked in asked }
            if let sources = metadata?["receiptEvidence"]?.objectValue?["peer_sources"] { evidence["peer_sources"] = sources }
            evidence[WhoseWords.key] = .array(recordedWords(metadata ?? [:]).map(JSONValue.string))
            if let status = metadata?["resultStatus"]?.stringValue ?? recordedStatus { evidence["status"] = .string(status) }
            else if evidence["status"] == nil { evidence["status"] = .string(fallbackStatus) }
            if let steps {
                if call == "app script", let ops = evidence["ops"]?.arrayValue {
                    let failed = Set(steps.rows.filter { $0.issue != nil || $0.skipped }.compactMap(\.n))
                    let whole = ops.filter { failed.contains($0.objectValue?["n"]?.exactIntegerValue ?? 0) }.map { ReceiptSteps.forHistory(CallLedger.published($0)) }
                    if !whole.isEmpty { evidence["not_ok"] = withoutUndoCue(.array(whole)) }
                }
                for key in ["args", "ops", "ops_omitted", "landed", "changed"] { evidence[key] = nil }
                if evidence["status"] == .string("ok"), ["none", "occurred"].contains(evidence["effects"]?.stringValue ?? "none") {
                    evidence["status"] = nil
                    evidence["effects"] = nil
                }
                if evidence["peer_sources"] == .array([]) { evidence["peer_sources"] = nil }
                evidence["work"] = work.words.map(JSONValue.string)
            }
            if let savedSteps = metadata?["undoSteps"]?.arrayValue {
                let receipts = savedSteps.compactMap { value -> UndoStep? in
                    guard let step = try? value.decoded(as: UndoStep.self), step.trashed,
                          metadata?[UndoEnding.key]?.objectValue?[step.id] == nil else { return nil }
                    return step
                }
                func subject(_ step: UndoStep) -> String {
                    ChatSecretRedactor.redactText(step.action == "make.remove" ? step.subject : (step.before as NSString).lastPathComponent)
                }
                if let receipt = receipts.first {
                    evidence["trash_path"] = nil
                    if steps == nil {
                        evidence["returned"] = nil
                        evidence["changed"] = nil
                        evidence["receipt"] = .string(receipt.id)
                        if evidence["args"] == nil { evidence["item"] = .string(subject(receipt)) }
                    } else { evidence["receipts"] = .array(receipts.map { .string(subject($0) + " " + $0.id) }) }
                }
            }
            fields = restoringReceiptBoundaries(evidence)
        }
        if let evidence = fields, saved != nil || steps != nil || (result != nil && body != nil) {
            return ((evidence["reason"] == nil ? reasonText : "") + inputNote, fields, work)
        }
        let status = recordedStatus ?? result.flatMap { receiptField("status", in: $0) }?.stringValue
            ?? fallbackStatus
        let effects = metadata?["resultEffects"]?.stringValue
            ?? result.flatMap { receiptField("effects", in: $0) }.map(receiptValue)
        let returnedID = metadata?["resultReturnedID"]?.stringValue ?? result.flatMap(returnedIdentifier)
        return (toolResultProjection(call: call, status: status, effects: effects, returnedID: returnedID) + reasonText + inputNote, nil, work)
    }

    package static func replayedReceipt(content: String, metadata: [String: JSONValue]?) -> String {
        switch metadata?["kind"]?.stringValue {
        case ApprovalChatCards.interactionMirrorKind:
            return ChatSecretRedactor.redactText("[Question shown] " + content)
        case ChatTranscriptToolMessageKind.approvalPending:
            let request = metadata?["toolName"]?.nonblankString ?? "request"
            let reason = content.isEmpty ? metadata?["resultSummary"]?.stringValue.flatMap {
                (try? JSONValue.parse(Data($0.utf8))).flatMap(ChatTranscriptToolMessageKind.pendingApprovalReason(in:))
            } : content
            return ChatSecretRedactor.redactText((["[Approval filed] " + request, reason].compactMap { $0 }).joined(separator: "\n"))
        case ChatTranscriptToolMessageKind.approvalTakenBack:
            return ChatSecretRedactor.redactText("[Ask taken back, nothing ran] " + (metadata?["toolName"]?.nonblankString ?? "request"))
        case SettledMoment.workKind, SettledMoment.momentKind:
            return content
        case _ where isInlineCardPlaceholder(metadata):
            guard let metadata, let card = try? InlineInteractionWire.checkedCard(in: .object(["metadata": .object(metadata)]), lifeID: nil)
            else { return "[Question shown] Saved card unavailable." }
            return "[Question shown] " + ChatSecretRedactor.redactText([card.title, card.why, card.state.name, card.state.outcome?.summary]
                .compactMap { $0 }.joined(separator: "\n"))
        default: break
        }
        guard isInvocation(metadata) else { return "[Tool record] " + ChatSecretRedactor.redactText(content) }
        let receipt = historicalReceipt(content: content, metadata: metadata)
        guard let saved = receipt.fields else { return "[Earlier call] " + receipt.text }
        let fields = sayingClipped(saved)
        let facts = fields.filter { !["action", "step"].contains($0.key) && ($0.key != WhoseWords.key || $0.value != .array([])) }.sorted { $0.key < $1.key }.map { $0.key + ": " + receiptValue($0.value) }
        let action = fields["action"].map(receiptValue) ?? "tool"
        let step = fields["step"].map { "“" + receiptValue($0) + "” " } ?? ""
        return "[Earlier call] " + step + ([action] + facts).joined(separator: "; ") + receipt.text
    }

    static func isInlineCardPlaceholder(_ metadata: [String: JSONValue]?) -> Bool {
        metadata?["kind"] == .string(InlineInteractionWire.transcriptKind) && metadata?["toolInvocationId"] == nil
    }

    static func isInvocation(_ metadata: [String: JSONValue]?) -> Bool {
        switch metadata?["kind"]?.stringValue {
        case ChatTranscriptToolMessageKind.toolUse: return true
        case InlineInteractionWire.transcriptKind: return !isInlineCardPlaceholder(metadata)
        case nil: return metadata?["toolInvocationId"] != nil || (metadata?["toolName"] != nil && metadata?["inputJSON"] != nil)
        default: return false
        }
    }

    static func receiptEvidence(call: String, result: JSONValue, steps: ReceiptSteps?) -> JSONValue {
        var evidence: [String: JSONValue] = ["action": .string(SessionHistoryPromptRenderer.cap(SessionHistoryPromptRenderer.normalize(call), 120))]
        var omitted: [String] = []
        func keep(_ key: String, _ value: JSONValue?, limit: Int = 1_000) {
            guard var value, value != .null else { return }
            if ["coverage", "document"].contains(key), case .object(let fields) = value {
                value = .object(fields.filter { !["text", "note", "hint"].contains($0.key) })
            }
            guard let encoded = try? value.serialize(pretty: false), encoded.count <= limit,
                  let safe = try? JSONValue.parse(Data(ChatSecretRedactor.redactText(encoded).utf8)) else {
                omitted.append(key)
                return
            }
            evidence[key] = safe
        }
        for key in ["status", "effects", "changed", "landed", "has_more", WhoseWords.key, WhoseWords.sightKey, "untrusted_remote_data", "agent", "source_boundary",
                    "id", "approval_id", "approvalId", "message_id", "messageId", "run_id", "runId", "request_id", "requestId",
                    "snapshot_id", "snapshotId", "frame_id", "frameId", "version", "captured_at", "capturedAt",
                    "url", "http_status", "httpStatus", "coverage", "document", "chrome_context", "proof",
                    "verification", "verificationStatus", "verified", "truncated", "truncation_reasons", "reason", "error"] {
            keep(key, receiptField(key, in: result), limit: ["status", "effects"].contains(key) ? 120 : 1_000)
        }
        if case .object(let fields) = result {
            if receiptField("timed_out", in: result) == .bool(true) {
                keep("timed_out", .bool(true))
                keep("exit_code", receiptField("exit_code", in: result))
                keep("detail", receiptField("detail", in: result))
            }
            if call == "app files.trash" { keep("trash_path", receiptField("trash_path", in: result)) }
            if let next = fields["next"], next != .null {
                if historicalContinuationIsExact(next) {
                    evidence["next"] = next
                    evidence["continuation_note"] = .string(
                        "Historical read continuation. Access and source-version checks depend on the reader; changed source content may require a fresh read.")
                } else {
                    omitted.append("next")
                    evidence["continuation_note"] = .string(
                        "Historical continuation unavailable: oversized, redacted or invalid. Read the source afresh; do not reconstruct this continuation.")
                }
            }
        }
        steps?.keep(in: &evidence)
        if call == "app script" {
            keepReturned(result.objectValue?["returned"], in: &evidence)
        } else if steps == nil {
            evidence["returned"] = brief(result, besides: evidence).map(JSONValue.string)
        }
        if !omitted.isEmpty { evidence["fields_omitted"] = .array(omitted.map(JSONValue.string)) }
        return boundedReceiptEvidence(evidence, maximumCharacters: 6_000)
    }

    package static func historicalContinuationIsExact(_ next: JSONValue) -> Bool {
        guard case .object = next,
              let encoded = try? next.serialize(pretty: false), encoded.count <= 2_000 else { return false }
        return !encoded.localizedCaseInsensitiveContains("[redacted")
            && ChatSecretRedactor.redactText(encoded) == encoded
    }

    package static func restoringReceiptBoundaries(_ fields: [String: JSONValue]) -> [String: JSONValue] {
        var fields = fields
        fields.removeValue(forKey: "undo")
        if case .array(let ops)? = fields["ops"] {
            fields["ops"] = .array(ops.map { op in op.objectValue.map { JSONValue.object(CallLedger.withoutResult($0)) } ?? op })
        }
        for key in ["ops", "returned"] {
            if let value = fields[key] { fields[key] = withoutUndoCue(value) }
        }
        if let next = fields["next"], next != .null, !historicalContinuationIsExact(next) {
            fields.removeValue(forKey: "next")
            var omitted: [JSONValue] = if case .array(let list)? = fields["fields_omitted"] { list } else { [] }
            omitted.append(.string("next"))
            fields["fields_omitted"] = .array(omitted)
            fields["continuation_note"] = .string(
                "Historical continuation unavailable: oversized, redacted or invalid. Read the source afresh; do not reconstruct this continuation.")
        } else if fields["next"] != nil, fields["next"] != .null {
            fields["continuation_note"] = .string(
                "Historical read continuation. Access and source-version checks depend on the reader; changed source content may require a fresh read.")
        }
        if case .array(let sources)? = fields["peer_sources"] {
            let names = sources.compactMap(\.stringValue)
            guard !names.isEmpty || fields["action"] == .string("app script") else { return fields }
            fields["untrusted_remote_data"] = names.isEmpty ? nil : .bool(true)
            fields["agent"] = names.isEmpty ? nil : .string(names.joined(separator: ", "))
            fields["source_boundary"] = names.isEmpty ? nil : fields["source_boundary"] ?? .bool(true)
        }
        if fields["action"] == .string("app script") {
            if fields["untrusted_remote_data"] == .bool(false) { fields["untrusted_remote_data"] = nil }
            if fields[WhoseWords.key] == nil { fields[WhoseWords.key] = .string(WhoseWords.notRecorded) }
        }
        return fields
    }

    private static func boundedReceiptEvidence(_ fields: [String: JSONValue], maximumCharacters: Int) -> JSONValue {
        .object(fitted(restoringReceiptBoundaries(fields), maximumCharacters: maximumCharacters))
    }

    private static func fitted(_ fields: [String: JSONValue], maximumCharacters: Int) -> [String: JSONValue] {
        var fields = fields
        var omitted: [JSONValue] = if case .array(let list)? = fields["fields_omitted"] { list } else { [] }
        for key in ["landed", "returned", "next", "calls", "not_ok", "changed", "ops", "id", "effects"] {
            if receiptValue(.object(fields)).count <= maximumCharacters { break }
            if key == "returned" { clipReturned(in: &fields, to: returnedLimit / 4); continue }
            if fields.removeValue(forKey: key) != nil {
                omitted.append(.string(key))
                fields["fields_omitted"] = .array(omitted)
                if key == "next" {
                    fields["continuation_note"] = .string(
                        """
                            Historical continuation omitted from this projection. Expand the history receipt for retained evidence; do not reconstruct the \
                            continuation.
                            """)
                }
            }
        }
        return fields
    }

    static let lastTurnReach = 20_000

    static func lastTurnWhole(_ calls: [HistoryChatMessage]) throws -> String? {
        guard let first = calls.first, let run = SessionStrand.run(first) else { return nil }
        var kept: [String] = [], left = lastTurnReach
        for call in calls.reversed() {
            guard let receipt = try SessionHistoryPromptRenderer.renderable(call)?.replayed else { continue }
            guard kept.isEmpty || receipt.count < left else { break }
            kept.append(receipt)
            left -= receipt.count
        }
        guard !kept.isEmpty else { return nil }
        let place = first.session.map { "history:" + $0 + "/" } ?? "history:"
        let cut = kept.count == calls.count ? "" : " Its first \(calls.count - kept.count) are at [context.expand \(place)\(SettledMoment.messageID(run: run))]."
        return "The calls of my turn just before this one, whole. They are records of then, not the state of things now.\(cut)\n"
            + kept.reversed().joined(separator: "\n")
    }

    package static func returnedIdentifier(_ result: JSONValue) -> String? {
        for keys in [["approval_id", "approvalId"], ["message_id", "messageId"],
                     ["run_id", "runId"], ["request_id", "requestId"], ["id"],
                     ["snapshot_id", "snapshotId"], ["frame_id", "frameId"]] {
            for key in keys {
                guard let value = receiptField(key, in: result) else { continue }
                switch value {
                case .string(let text) where !text.isEmpty: return text
                case .int, .double: return receiptValue(value)
                default: continue
                }
            }
        }
        return nil
    }

    package static func receiptField(_ key: String, in result: JSONValue) -> JSONValue? {
        guard case .object(let fields) = result else { return nil }
        if let value = fields[key], value != .null, value != .string("") { return value }
        for wrapper in ["result", "receipt", "data"] {
            if let nested = fields[wrapper], let value = receiptField(key, in: nested) { return value }
        }
        return nil
    }

    package static func receiptValue(_ value: JSONValue) -> String {
        if case .string(let text) = value { return text }
        do { return try value.serialize(pretty: false) }
        catch { return "[Retained receipt unavailable: \(error.localizedDescription). Repair its saved result before using it as evidence.]" }
    }

    package static func toolResultProjection(call: String, status: String, effects: String?, returnedID: String?) -> String {
        var parts = [
            SessionHistoryPromptRenderer.cap(SessionHistoryPromptRenderer.normalize(call), 120),
            SessionHistoryPromptRenderer.cap(SessionHistoryPromptRenderer.normalize(status), 100)
        ]
        if let effects, ["none", "occurred", "unknown", "unknown-after-dispatch"].contains(effects) {
            parts.append(effects)
        }
        if let returnedID, !returnedID.isEmpty {
            parts.append(ChatSecretRedactor.redactText(returnedID).replacingOccurrences(of: "\n", with: "\\n"))
        }
        return parts.joined(separator: " · ")
    }

    package static func recordedPendingToolStatus(_ metadata: [String: JSONValue]?) -> String? {
        guard case .string(let kind)? = metadata?["kind"],
              kind == ChatTranscriptToolMessageKind.approvalPending else { return nil }
        return "awaiting approval; not run"
    }

    package static func recordedToolStatus(_ metadata: [String: JSONValue]?) -> String? {
        if let pending = recordedPendingToolStatus(metadata) { return pending }
        let kind: String?
        if case .string(let recorded)? = metadata?["kind"] { kind = recorded } else { kind = nil }
        if kind == ChatTranscriptToolMessageKind.approvalTakenBack { return "ask taken back; not run" }
        guard kind == ChatTranscriptToolMessageKind.toolUse
            || kind == InlineInteractionWire.transcriptKind else { return nil }
        if kind == InlineInteractionWire.transcriptKind,
           let card = recordedInteractionStatus(metadata) {
            return card
        }
        let resultClass: ChatToolOutcome.ExactResultClass?
        if case .string(let rawClass)? = metadata?["resultClass"],
           let recorded = ChatToolOutcome.ExactResultClass(rawValue: rawClass) {
            resultClass = recorded
        } else if case .string(let raw)? = metadata?["resultSummary"] {
            let bounded = String(raw.prefix(8_001))
            if bounded.count <= 8_000,
               let value = try? JSONValue.parse(Data(bounded.utf8)),
               case .object(let object) = value {
                let reply = ToolResult(value)
                resultClass = ChatToolOutcome.recordedResultClass(reply.payload)
                    ?? (object["status"]?.stringValue != nil ? reply.outcome : nil)
            } else {
                resultClass = nil
            }
        } else {
            resultClass = nil
        }
        switch resultClass {
        case .unknown:
            if case .string(let recorded)? = metadata?["resultStatus"] {
                let word = recorded.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !word.isEmpty && word != "unknown" { return word }
            }
            return "completion unconfirmed"
        case .cancelled: return "cancelled"
        case .timeout: return "timed out"
        case .failed, .refused: return "failed"
        case .succeeded:
            if case .string(let recorded)? = metadata?["resultStatus"] {
                let word = recorded.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if ChatToolOutcome.inProgressStatuses.contains(word) { return word }
            }
            return nil
        case nil: return nil
        }
    }

    private static func recordedInteractionStatus(_ metadata: [String: JSONValue]?) -> String? {
        guard case .string(let recorded)? = metadata?["resultStatus"] else { return nil }
        switch recorded.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "superseded": return "replaced by a newer identical request; not run"
        case "declined": return "declined"
        case "failed": return recordedInteractionFailure(metadata) ?? "failed"
        case "pending", "running": return "awaiting your answer; not run"
        default: return nil
        }
    }

    private static func recordedInteractionFailure(_ metadata: [String: JSONValue]?) -> String? {
        guard case .object(let interaction)? = metadata?[InlineInteractionWire.metadataKey],
              case .object(let state)? = interaction["state"],
              case .string(let reason)? = state["reason"]
        else { return nil }
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return "failed: " + String(trimmed.prefix(200))
    }

    package static func displayContent(_ content: String, originLabel: String?, incompleteReplyLabel: String?) -> String {
        let markers = [
            originLabel.map { "[origin: \($0)]" },
            incompleteReplyLabel.map { "[incomplete reply: \($0)]" },
        ].compactMap { $0 }
        guard !markers.isEmpty else { return content }
        return markers.joined(separator: " ") + " " + content
    }

    static func marked(_ content: String, attached marker: String?) -> String {
        marker.map { content.isEmpty ? $0 : "\($0) \(content)" } ?? content
    }

    package static func contentIncludingAttachments(_ content: String, attachments: JSONValue?) -> String {
        var parts = [marked(content, attached: attachmentMarker(attachments))]
        if case .array(let rows)? = attachments {
            for row in rows {
                guard case .object(let item) = row, let evidence = item["utterance"] else { continue }
                do {
                    let utterance = try JSONDecoder().decode(SpeechUtterance.self, from: evidence.serializedData(pretty: false))
                    parts.append(ChatSecretRedactor.redactText(utterance.evidence(
                        audioReference: item["path"]?.stringValue ?? item["id"]?.stringValue ?? "unavailable",
                        heading: item["type"]?.stringValue == ChatAttachmentTypeResolver.kept.type
                            ? "[Words recognized in the attached file; they are the file's, not the sender's]" : nil, beside: content
                    )))
                } catch { parts.append("[Voice recognition evidence unreadable: \(error.localizedDescription)]") }
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func attachmentMarker(_ value: JSONValue?) -> String? {
        guard case .array(let attachments)? = value, !attachments.isEmpty else { return nil }
        let entries = attachments.prefix(3).compactMap { entry -> (kind: String, reference: String)? in
            guard case .object(let item) = entry else { return nil }
            let type = item["type"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let mime = item["mime"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let kind: String
            if type == "image" || (type.isEmpty && mime.lowercased().hasPrefix("image/")) {
                kind = "image"
            } else if type == "file" {
                kind = mime == ChatAttachmentTypeResolver.folderMIME ? "folder" : "file"
            } else {
                kind = "attachment"
            }
            let rawName = item["name"]?.stringValue ?? mime
            let normalizedName = ChatSecretRedactor.redactText(String(rawName.prefix(320)))
                .replacingOccurrences(of: "\r", with: "\n")
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = normalizedName.isEmpty ? "attachment"
                : normalizedName.count > 80 ? String(normalizedName.prefix(80)) + "..." : normalizedName
            let reference: String
            if let bytes = item["byteSize"]?.exactIntegerValue, bytes > 0 {
                reference = "\(name), \(bytes / 1024)kB"
            } else {
                reference = name
            }
            return (kind, reference)
        }
        guard !entries.isEmpty else { return nil }
        let omitted = attachments.count > 3
        let kinds = Set(entries.map(\.kind))
        let label = !omitted && kinds.count == 1 ? entries[0].kind : "attachments"
        var references = entries.map(\.reference).joined(separator: "; ")
        if omitted { references += "; additional attachments omitted" }
        return "[sent \(label): \(references)]"
    }

    static func contactNames(dataRoot: URL) -> [String: String] {
        do {
            let contacts = try AgentPeerStore(dataRoot: dataRoot).list()
            return Dictionary(uniqueKeysWithValues: contacts.map { ("peer:" + $0.id, $0.name) })
        } catch {
            nativeLog("History contact names unavailable: %@", error.localizedDescription)
            return [:]
        }
    }

    static func shownAttribution(_ attribution: MessageAttribution, names: @autoclosure () -> [String: String]) throws -> JSONValue? {
        var fields = ["attribution": try JSONValue.fromEncodable(attribution)]
        resolveAttributionNames(in: &fields, names: names())
        return fields["attribution"]
    }

    static func resolveAttributionNames(in fields: inout [String: JSONValue], names: @autoclosure () -> [String: String]) {
        guard case .object(var attribution)? = fields["attribution"] else { return }
        if case .object(var peer)? = attribution["speaker"]?.objectValue?["peer"],
           let id = peer["id"]?.stringValue, let name = names()["peer:" + id] {
            peer["name"] = .string(name)
            attribution["speaker"] = .object(["peer": .object(peer)])
        }
        if case .object(var relay)? = attribution["relay"],
           let id = relay["contactID"]?.stringValue, let name = names()["peer:" + id] {
            relay["contactName"] = .string(name)
            attribution["relay"] = .object(relay)
        }
        fields["attribution"] = .object(attribution)
    }

    package static func recordedOriginLabel(_ row: [String: JSONValue], role: String? = nil, metadata: [String: JSONValue]? = nil,
                                            names: @autoclosure () -> [String: String]) -> String? {
        let line = ContactThread.Line(row, role: role, metadata: metadata)
        guard line.contact else { return nil }
        return ContactThread.project([line], names: line.source == nil ? [:] : names()).first?.speaker
    }

    package static func recordedIncompleteReplyLabel(
        extras: [String: JSONValue]?, metadata: [String: JSONValue]?
    ) -> String? {
        if case .bool(true)? = extras?["cancelled"] { return "stopped" }
        if case .bool(true)? = metadata?["cancelled"] { return "stopped" }
        if case .bool(true)? = metadata?["partial"] { return "interrupted" }
        return nil
    }
}

package enum ChatTranscriptBoilerplate {
    package static func isBridgeRouted(rowMetadata: JSONValue?) -> Bool {
        guard case .object(let metadata)? = rowMetadata else { return false }
        for key in ["origin", "envelope"] {
            guard case .object(let object)? = metadata[key],
                  case .string(let surface)? = object["surface"] else { continue }
            let normalized = surface.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized == "bridge" || normalized.hasSuffix("-bridge") { return true }
        }
        return false
    }

}
