import SenseCore
import Foundation
import Synchronization
import MacNerves
import NativeAgentCore
import DeskCore
import MindCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeAgentEngine+DeviceSyncSnapshots.swift` | Publish phone snapshots and route phone face actions |

extension NativeAgentEngine {
    @concurrent func mobileChatMessages(sessionId: String, limit: Int, beforeID: String? = nil,
                                        throughID: String? = nil) async throws -> ChatTranscriptSnapshot {
        guard let safeID = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { throw CocoaError(.fileReadInvalidFileName) }
        // A phone read prepares the same cards and attachments without mounting saved rows in the Mac's live slot.
        var projection = try await transcripts.readTranscriptProjection(safeSessionId: safeID, cached: true)
        if !projection.isComplete {
            projection = try await transcripts.readTranscriptProjection(safeSessionId: safeID, cached: false)
        }
        guard projection.isComplete else { throw DeviceSyncError.underlying(message: "The complete chat history is unavailable.") }
        var page = ChatTranscriptSnapshot(sessionId: sessionId, messages: [], transcriptGeneration: nil)
        let messages = projection.messages
        var end = messages.endIndex
        if let anchor = (beforeID ?? throughID)?.lowercased() {
            guard !anchor.isEmpty, let index = messages.firstIndex(where: { Self.phoneMessageID($0.id).lowercased() == anchor }) else {
                page.readError = "That message is no longer in this chat on the Mac."
                return page
            }
            end = beforeID == nil ? index + 1 : index
        }
        let indices = Array((0..<end).reversed().lazy.filter { !messages[$0].isAgentOwnTurnInput }.prefix(limit + 1))
        page.hasOlder = indices.count > limit
        let selected = indices.prefix(limit).reversed()
        guard var first = selected.first, var last = selected.last else { return page }
        func foldNeighbor(_ index: Int) -> Bool {
            let row = messages[index]
            return (row.role == "tool" && row.metadata?.interactionMirror == nil)
                || (row.role == "system" && row.content.hasPrefix("[tool:"))
        }
        while first > 0 && foldNeighbor(first) && foldNeighbor(first - 1) { first -= 1 }
        while last + 1 < messages.count && foldNeighbor(last) && foldNeighbor(last + 1) { last += 1 }
        let rows = selected.map { messages[$0] }
        let faces = await mobileTranscriptFaces(rows, context: messages[first...last])
        var toolsByRun: [String: [ToolEvent]] = [:]
        let replyRuns = Set(rows.compactMap { $0.role == "assistant" ? $0.runId : nil })
        var lastReplyByRun: [String: String] = [:]
        for row in messages where row.role == "assistant" {
            if let run = row.runId, replyRuns.contains(run) { lastReplyByRun[run] = row.id }
        }
        let selectedIDs = Set(rows.map(\.id))
        for row in messages where row.role == "tool" && row.metadata?.kind == "tool_use" {
            if let run = row.runId, let reply = lastReplyByRun[run], selectedIDs.contains(reply), let rawName = row.metadata?.toolName {
                let name = ToolNameAliases.shown(rawName, inputJSON: row.metadata?.inputJSON).name
                let output = row.metadata?.resultSummary.flatMap { try? JSONValue.parse(Data($0.utf8)) }
                let outcome = output.map { value in
                    let reply = ToolResult(value)
                    return ChatToolOutcome.recordedResultClass(reply.payload) ?? reply.outcome
                }?.rawValue ?? "unknown"
                let detail = output.map { [ChatToolOutcome.explanation($0), ChatToolOutcome.remedy($0)].compactMap { $0 }.joined(separator: " · ") }
                let seq = toolsByRun[run, default: []].count + 1
                toolsByRun[run, default: []].append(ToolEvent(name: name,
                    seq: seq,
                    activity: ToolActivityPresentation.finished(name, outcome: outcome, detail: detail),
                    outcome: outcome, resultDetail: detail))
            }
        }
        for message in rows {
            let events = message.runId.flatMap { lastReplyByRun[$0] == message.id ? toolsByRun[$0] : nil } ?? []
            var row = ChatMessageRecord(id: Self.phoneMessageID(message.id), sessionId: message.sessionId, role: message.role,
                content: TurnSecretRedactor.redactText(message.content), createdAt: message.createdAt, runId: message.runId,
                source: message.source, metadata: message.metadata)
            do {
                row.metadata = try row.metadata.map(Self.phoneDisplayCopy)
                // Tool input is embedded JSON, not prose: redact its values without breaking its keys or syntax.
                if let input = message.metadata?.inputJSON {
                    do {
                        row.metadata?.inputJSON = try TurnTraceRedactor.redactValue(JSONValue.parse(Data(input.utf8))).serialize(pretty: false)
                    } catch {
                        // This row alone has unreadable input. Keep its outcome, provenance and siblings; name the display gap.
                        row.metadata?.inputJSON = nil
                        let prior = row.metadata?.error
                        row.metadata?.error = [prior, "Phone tool input unavailable: saved input is not readable JSON."]
                            .compactMap { $0 }.joined(separator: " · ")
                    }
                }
                row.face = try faces[message.id].map(Self.phoneDisplayCopy)
                if !events.isEmpty { row.toolEvents = try Self.phoneDisplayCopy(events) }
                // The phone draws a row's card as its matter's Inbox row, named by the card's id (`interaction:` and that id).
                if let projected = message.inlineCards.first {
                    var card = projected.interaction
                    card.continuation = nil
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    // Stable bytes: an unchanged card never reads as a changed transcript, so the phone never rebuilds a chat for nothing.
                    encoder.outputFormatting = [.sortedKeys]
                    row.interactionJSON = try Self.phoneDisplayJSON(card, encoder: encoder).serialize(pretty: false)
                    row.interactionDescriptorJSON = try Self.phoneDisplayJSON(projected.descriptor, encoder: encoder).serialize(pretty: false)
                    row.interactionSessionID = projected.sessionID
                    row.cardFaceJSON = try Self.phoneDisplayJSON(projected.face(answers: nil), encoder: encoder).serialize(pretty: false)
                }
            } catch {
                // One row the phone copy cannot prepare is that row's own failure, named with its cause; its siblings still cross.
                row.metadata = nil
                row.toolEvents = nil
                row.face = TranscriptRowFace(seat: TranscriptRowFace.plain(message).seat,
                    line: "This row could not be prepared for the phone.", failed: true, detail: String(describing: error))
            }
            page.messages.append(row)
        }
        return page
    }

    /// Only display values cross this projection; row/session/run identities remain the transcript owner's values.
    private nonisolated static func phoneDisplayJSON<Value: Encodable>(_ value: Value, encoder: JSONEncoder) throws -> JSONValue {
        let object = try JSONValue.parse(encoder.encode(value))
        // This is a typed display schema: a card's `secret.signIn.token` is an endpoint, not a credential field.
        // Withholding by argument name belongs only to the tool-input object above.
        return object.mapStrings(TurnSecretRedactor.redactText)
    }

    private nonisolated static func phoneDisplayCopy<Value: Codable>(_ value: Value) throws -> Value {
        let data = try phoneDisplayJSON(value, encoder: JSONEncoder()).serializedData(pretty: false)
        return try JSONDecoder().decode(Value.self, from: data)
    }

    @concurrent
    private func mobileTranscriptFaces(_ messages: [ChatMessage], context: ArraySlice<ChatMessage>) async -> [String: TranscriptRowFace] {
        let receiptTitle = await transcripts.readFirstConversationReceiptTitle()
        let presentation = transcripts.presentation
        var faces = Dictionary(uniqueKeysWithValues: messages.map {
            ($0.id, TranscriptRowFace.read($0, receiptTitle: receiptTitle))
        })
        var folds: [(key: String, rows: [ChatMessage])] = []
        for group in TranscriptGrouping.groups(context) where group.isToolGroup {
            if group.messages.count == 1, group.messages[0].metadata?.interactionMirror != nil { continue }
            guard group.messages.contains(where: { row in
                guard let face = faces[row.id] else { return false }
                return face.asks != true && face.receipt == nil
            }) else { continue }
            let foldRows = group.messages.filter { row in
                let face = faces[row.id] ?? TranscriptRowFace.read(row, receiptTitle: receiptTitle)
                return face.asks != true && face.receipt == nil
            }
            guard let first = foldRows.first else { continue }
            folds.append(("headline:" + first.id, foldRows))
        }
        let keys = folds.map(\.key)
        let prior = await presentation.copies(keys)
        var preparations: [String: String] = [:]
        for fold in folds where prior[fold.key]?.copyWords(readyOnly: true) == nil {
            preparations[fold.key] = await transcripts.prepareToolFold(fold.rows)
        }
        let copies = await presentation.copies(keys + messages.map { "detail:" + $0.id })
        for fold in folds {
            let copy = copies[fold.key]
            if let prepared = preparations[fold.key], copy?.copyWords(readyOnly: true) == nil, prior[fold.key]?.copyWords() != prepared {
                nativeLog("[DeviceSync] Tool fold %@ has no prepared headline: %@", fold.rows[0].id, prepared)
            }
            let headline = copy?.copyWords()
            for row in fold.rows { faces[row.id]?.headline = headline }
        }
        for message in messages {
            faces[message.id]?.detail = copies["detail:" + message.id]?.copyWords()
        }
        return faces
    }

    @MainActor public func mobileProviderCatalogSnapshot() async throws -> (providers: [NAProviderCatalogProvider], routing: ProviderRoutingSnapshot) {
        switch await providers.refreshSettings(refreshCatalog: false, cause: { error, _ in error.localizedDescription }) {
        case .loaded(let snapshot):
            return (snapshot.providers.map(NAProviderCatalogProvider.init), snapshot.routing)
        case .failed(let detail):
            throw ProviderRoutingError.underlying(detail)
        }
    }
}

extension NativeAgentEngine {
    /// Derive stable UUIDs for non-UUID transcript ids so every phone snapshot names the same message.
    nonisolated static func phoneMessageID(_ id: String) -> String {
        if UUID(uuidString: id) != nil { return id }
        return TranscriptMessageID.derived(id).uuidString
    }
}

private enum WorkOverviewApprovalCache {
    static let state = Mutex<(records: [ApprovalRecord], requests: [ApprovalRequest])?>(nil)
}

extension NativeAgentEngine {
    func turnSessionsFace() async -> TurnSessionsFace? {
        let projection = await self.turns.turnFaceProjection
        return await projection?.sessionsFace()
    }

    func workOverview() async -> (
        overview: WorkOverview, deskItems: [DeskItem]?,
        approvals: Result<[ApprovalRequest], Error>, inbox: Result<[InboxItemRecord], Error>,
        jobEvidence: Result<[DeskExecutionEvidence], Error>
    ) {
        // A standard pass may follow a source change the board has not read yet; it reads behind any read in flight.
        let board = await self.desk.refreshPage().board!
        let lifecycles = await self.turns.lifecycleBySession
        let approvals = board.approvals.map { records in
            let links = Dictionary(uniqueKeysWithValues: lifecycles.values.compactMap { state -> (String, String)? in
                guard let approval = TurnCardReadout.approval(
                    for: state, approvals: records,
                    parseTimestamp: UserDisplayFormatters.parseISOTimestamp
                ) else { return nil }
                return (approval.approvalId, state.identity.turnId)
            })
            let base: [ApprovalRequest]
            if let cached = WorkOverviewApprovalCache.state.withLock({ $0 }), cached.records == records {
                base = cached.requests
            } else {
                let built = records.map(ApprovalRequest.init(record:))
                WorkOverviewApprovalCache.state.withLock { $0 = (records, built) }
                base = built
            }
            return base.map { request in
                var row = request
                row.chatOriginTurnId = links[request.id]
                return row
            }
        }
        let jobEvidence: Result<[DeskExecutionEvidence], Error> = board.agentJobs.unavailableReason.map {
            .failure(NSError(domain: "Jobs", code: 1, userInfo: [NSLocalizedDescriptionKey: $0]))
        } ?? .success(board.agentJobs.items.filter { $0.desk != nil }.map(DeskMovementPresentation.evidence(of:)))
        return (board.overview!, board.deskState?.items, approvals, board.inbox, jobEvidence)
    }
    /// Published faces, with Memories drawn from its owner's ios-disclosed packet. No phone face means no Memories entry yet.
    @MainActor func pageFaces() async -> [String: PartFaceSnapshot] {
        var snapshots = await self.pages.snapshots
        snapshots["memories"] = await self.phoneMemoryPages.snapshots["memories"]
        return snapshots
    }
    @MainActor func faceAction(page: String, row: String, action: String, value: String?, device: String,
                               expectedPageRevision: String? = nil) async throws -> String? {
        let pages = page == "memories" || page.hasPrefix("memories/") ? self.phoneMemoryPages : self.pages
        let result = try await pages.act(page: page, row: row, action: action, value: value, door: "phone", device: device,
            expectedPageRevision: expectedPageRevision)
        // The phone's following Inbox readback must include this completed action, even before its source event is delivered.
        if page == "inbox" { _ = await settle { await self.desk.refreshPage() } }
        return result
    }
    @MainActor func faceOutcome(page: String, row: String, action: String, value: String?, values: [String: PartFace.Value]?,
                                       formRevision: String?, device: String,
                                       expecting: PartFace.Call, operation: UUID, undoOf: UUID?, checking: Bool,
                                       expectedPageRevision: String?) async throws -> FaceActOutcome {
        let pages = page == "memories" || page.hasPrefix("memories/") ? self.phoneMemoryPages : self.pages
        if checking { return await pages.reconcile(page: page, row: row, value: value, values: values, expecting: expecting) }
        do {
            var outcome = try await pages.actOutcome(page: page, row: row, action: action, value: value, values: values,
                                              formRevision: formRevision,
                                              door: "phone", device: device, expecting: expecting, operation: operation, undoOf: undoOf,
                                              expectedPageRevision: expectedPageRevision)
            let request = PageActRequest(page: page, row: row, action: action,
                                         value: values.map(PartFace.Value.object) ?? value.map(PartFace.Value.string),
                                         expectedRevision: formRevision, expectedCall: expecting, expectedPageRevision: expectedPageRevision)
            outcome.failure = outcome.failure.map { EngineFaceActs.redacted($0, act: .pageAct(request)) }
            return outcome
        } catch let error as PartCallError {
            return .interrupted(WireFailure(code: error.code, message: error.message, cause: nil, effects: .none))
        }
    }
    func decidePhoneApproval(id: String, decision: String, device: String) async throws -> ApprovalRecord {
        let provenance = ApprovalResolutionProvenance.signedIOS(clientID: device, decidedBy: "ios_signed_operator")
        let resolved = try await self.ports.backgroundWork.approvals.resolveApproval(id: id, decision: decision, provenance: provenance,
            turn: provenance.resolvingTurn(dataRoot: dataRoot))
        // Queue after any pre-decision read and await publication before returning to the phone's readback.
        _ = await settle { await self.desk.refreshPage() }
        return resolved
    }

    @MainActor func answerPhoneInteraction(_ fields: [String: String], device: String) async throws -> [String: String] {
        if fields["action"] == "open", let item = fields["itemID"], fields.count == 2 {
            let pointer = try await InlineInteractionDelivery.pointer(id: item, dataRoot: self.dataRoot)
            return ["status": "ok", "ok": "true", "sessionID": pointer.sessionID]
        }
        // Deployed forms may contain a key/token. No credential is accepted, copied into a call, or reflected in an error.
        let allowed: Set<String> = ["sessionID", "interactionID", "revision", "action", "choice", "scope"]
        guard Set(fields.keys).isSubset(of: allowed) else {
            throw PartCallError(code: "mac_required", message: "Enter credentials in the protected entry on the Mac. Nothing was changed.")
        }
        guard let session = fields["sessionID"], NativeAgentChatSessionID.normalizedPathComponent(session) == session,
              let id = fields["interactionID"], let revision = fields["revision"].flatMap(Int.init),
              let action = fields["action"], ["primary", "decline", "verify"].contains(action),
              let card = try await interactions.interaction(id: id, sessionID: session),
              card.revision == revision else {
            throw PartCallError(code: "card_changed", message: "This card changed or is unavailable. Refresh the conversation before answering.")
        }
        let matter = "interaction:" + id
        if action == "verify" {
            // Check only: the canonical verifier reads the saved owners and runs no setup effect.
            let selection = try await interactions.selectionForReturn(card)
            _ = await interactions.completeIfVerified(id: id, sessionID: session, expectedRevision: revision,
                selection: selection, scope: card.kind == .modelChoice ? .persistent : nil, includeRetryable: true)
        } else {
            let answer: String
            if action == "decline" { answer = "reject" }
            else if let choice = fields["choice"], let index = card.options.firstIndex(where: { $0.id == choice }) {
                if card.kind == .modelChoice, let scope = fields["scope"], scope != card.primaryScope?.rawValue {
                    throw PartCallError(code: "mac_required", message: "Change the saved group model in Providers on the Mac. Nothing was changed.")
                }
                answer = "interaction_choice_\(index)"
            } else {
                throw PartCallError(code: "mac_required", message: "Complete this setup in its control on the Mac, then Check again here.")
            }
            _ = try await faceAction(page: "inbox", row: matter, action: answer, value: nil, device: device)
        }
        let after: InlineInteraction
        do {
            guard let found = try await interactions.interaction(id: id, sessionID: session) else {
                return ["status": "outcome_unknown", "result_class": "unknown",
                    "message": "The answer returned, but its card is absent from readback. Check before repeating it."]
            }
            after = found
        } catch {
            return ["status": "outcome_unknown", "result_class": "unknown",
                "message": "The answer returned, but its card readback failed. Check before repeating it: "
                    + TurnSecretRedactor.redactText(error.localizedDescription)]
        }
        switch after.state {
        case .pending, .running, .unknown, .stopped, .superseded:
            return ["status": "pending", "result_class": "unknown", "state": after.state.name,
                "message": "The saved card is \(after.state.name); completion is not confirmed. "
                    + "Refresh the conversation and finish setup on the Mac if needed."]
        case .settled, .declined, .failed: break
        }
        let failed = after.continuationFailure ?? after.state.failureReason
        return ["status": failed == nil ? "ok" : "error", "ok": failed == nil ? "true" : "false", "state": after.state.name,
            "message": failed ?? after.state.outcome?.summary ?? (after.state == .declined ? after.declineConsequence : "The card is \(after.state.name).")]
    }
    func mobileOtherRoomExchanges() async throws -> [OtherRoomExchange] {
        try await AgentContactThreads.otherRooms(root: self.dataRoot, contacts: self.contacts).map { event in
            OtherRoomExchange(id: event.id, sessionID: event.sessionID, contactID: event.contactID,
                contact: TurnSecretRedactor.redactText(event.contact), agent: TurnSecretRedactor.redactText(event.agent), at: event.at,
                message: TurnSecretRedactor.redactText(event.message), reply: TurnSecretRedactor.redactText(event.reply))
        }
    }
    func pendingMemoryProposals() async throws -> DeviceSyncSnapshotRows {
        (try await self.memory.proposals(status: "pending")).map(MemoryProposalRecord.init)
    }
    func mobileToolCatalog() async throws -> [MobileToolCatalogRecord] {
        let native = MobileToolCatalog.records(from: try await self.tools.loadCatalog())
        let root = self.dataRoot
        // Use the Tools page’s checked all-kind owner so executable parts remain visible alongside guidance.
        let abilities = try await Task.detached(priority: .utility) {
            try Parts(root: root).rows(kind: nil).map { row in
                let checked = try JSONRow(.object(row))
                let id = try checked.string("id")
                let kind = try checked.string("kind")
                return MobileToolCatalogRecord(id: "ability:" + id, name: try checked.string("name"),
                    kind: kind, status: try checked.optionalString("status"),
                    description: try checked.optionalString("unavailableReason") ?? checked.optionalString("description"))
            }
        }.value
        return abilities + native
    }
    func knowledgeGraphSnapshotData() async throws -> Data {
        try await AgentGraphReads.canonicalKnowledgeGraphSnapshotData(
            graphPath: self.dataRoot.appendingPathComponent("memory/memory.sqlite"), surface: "ios")
    }
    @MainActor func closePinnedChatSession(_ sessionID: String) async throws -> Bool {
        switch try await self.transcripts.closePinnedTab(sessionID) {
        case .closed: return true
        case .refusedAlreadyUnpinned: return false
        case .refusedInvalidSessionID: throw CocoaError(.fileReadInvalidFileName)
        }
    }
    @MainActor
    func remoteMacControl(payload: [String: String], turn: Turn) async throws -> [String: String] {
        let method = payload["method"] ?? ""
        guard let action = PhoneMacControlAction.resolve(payload) else {
            return ["status": "error", "message": "Unknown mac_control method: \(method)"]
        }
        if Set(["runShell", "readFile", "writeFile", "listDirectory", "moveFile", "trashFile"]).contains(method) {
            let policy = try await self.trust.load()
            guard policy.macControlPolicy?.remoteFromIosAllowed == true,
                  policy.filePolicy?.outsideWorkspaceDefault == "allow"
                    || policy.permissionLevel == "full_mac_os" else {
                return [
                    "status": "error",
                    "message": "\(method) requires Full Mac access with iOS remote enabled on the Mac.",
                ]
            }
        }

        var body: [String: Any] = ["trigger": "ios"]
        for (key, value) in payload where key != "method" && key != "trigger" {
            body[key] = value
        }
        if action == .volume {
            guard let level = payload["value"].flatMap(Int.init), MacVolumeRequest.percentRange.contains(level) else {
                return ["status": "error", "message": "Volume must be between 0% and 100%."]
            }
            body.removeValue(forKey: "action")
            body.removeValue(forKey: "value")
            body["level"] = level
        }
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        let receipt = try await ports.deviceSyncPlatform.runMacControl(path: action.path, bodyData: bodyData,
                                                     turn: turn, context: .init(dataRoot: self.dataRoot))
        let reply = ToolResult(receipt)
        let result = reply.payload.foundationObject as? [String: Any] ?? [:]

        let nestedOutput = result["output"] as? [String: Any]
        func responseValue(_ key: String) -> Any? {
            result[key] ?? nestedOutput?[key]
        }

        var passthrough: [String: String] = [:]
        for (key, value) in result where !(value is NSNull) {
            if let string = value as? String {
                passthrough[key] = string
            } else {
                passthrough[key] = "\(value)"
            }
        }
        if let nestedOutput {
            for (key, value) in nestedOutput where passthrough[key] == nil && !(value is NSNull) {
                if let string = value as? String {
                    passthrough[key] = string
                } else {
                    passthrough[key] = "\(value)"
                }
            }
        }

        // A status the owner did not give stays absent; the phone judges the outcome by result_class.
        passthrough["status"] = (responseValue("status") as? String) ?? passthrough["status"]
        passthrough["result_class"] = reply.outcome.rawValue

        let resultText: String
        if (responseValue("output_kind") as? String) == "binary_data" {
            resultText = (responseValue("stdout") as? String) ?? "<binary output>"
        } else if let content = responseValue("content") as? String {
            resultText = content
        } else if let stdout = responseValue("stdout") as? String, !stdout.isEmpty {
            resultText = stdout
        } else if let stderr = responseValue("stderr") as? String, !stderr.isEmpty {
            resultText = stderr
        } else if let nestedOutput {
            resultText = String(decoding: try JSONSerialization.data(withJSONObject: nestedOutput, options: [.sortedKeys]), as: UTF8.self)
        } else {
            resultText = (responseValue("error") as? String) ?? ""
        }
        passthrough["result"] = resultText
        return passthrough
    }

}
