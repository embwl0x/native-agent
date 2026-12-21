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
    func mobileReceiptTitle() async -> String? {
        await transcripts.readFirstConversationReceiptTitle().flatMap { $0.isEmpty ? nil : $0 }
    }

    @concurrent func mobileChatMessages(sessionId: String, limit: Int, receiptTitle: String?, beforeID: String? = nil,
                                        throughID: String? = nil) async throws
        -> (page: ChatTranscriptSnapshot, revision: TranscriptsFacade.PhoneTranscriptRevision) {
        guard let safeID = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { throw CocoaError(.fileReadInvalidFileName) }
        let (selection, revision) = try await transcripts.readPhoneTranscript(
            safeSessionId: safeID, limit: limit, beforeID: beforeID, throughID: throughID, receiptTitle: receiptTitle)
        var page = ChatTranscriptSnapshot(sessionId: sessionId, messages: [],
            transcriptGeneration: revision.generation)
        if selection.missingAnchor {
            page.readError = "That message is no longer in this chat on the Mac."
            return (page, revision)
        }
        page.hasOlder = selection.hasOlder
        let rows = selection.messages
        guard !rows.isEmpty else { return (page, revision) }
        let faces = await mobileTranscriptFaces(rows, folds: selection.folds, receiptTitle: receiptTitle)
        for (index, message) in rows.enumerated() {
            var events: [ToolEvent] = []
            for tool in selection.tools[index] ?? [] {
                if let event = Self.phoneToolEvent(tool, seq: events.count + 1) { events.append(event) }
            }
            var row = ChatMessageRecord(id: Self.phoneMessageID(message.id), sessionId: message.sessionId, role: message.role,
                content: TurnSecretRedactor.redactText(message.content), createdAt: message.createdAt, runId: message.runId,
                source: message.source, metadata: message.metadata)
            do {
                row.metadata = try row.metadata.map(Self.phoneDisplayCopy)
                if let input = message.metadata?.inputJSON {
                    do {
                        row.metadata?.inputJSON = try TurnTraceRedactor.redactValue(JSONValue.parse(Data(input.utf8))).serialize(pretty: false)
                    } catch {
                        row.metadata?.inputJSON = nil
                        let prior = row.metadata?.error
                        row.metadata?.error = [prior, "Phone tool input unavailable: saved input is not readable JSON."]
                            .compactMap { $0 }.joined(separator: " · ")
                    }
                }
                row.face = try faces[message.id].map(Self.phoneDisplayCopy)
                if !events.isEmpty { row.toolEvents = try Self.phoneDisplayCopy(events) }
                if let projected = message.inlineCards.first {
                    var card = projected.interaction
                    card.continuation = nil
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    encoder.outputFormatting = [.sortedKeys]
                    row.interactionJSON = try Self.phoneDisplayJSON(card, encoder: encoder).serialize(pretty: false)
                    row.interactionDescriptorJSON = try Self.phoneDisplayJSON(projected.descriptor, encoder: encoder).serialize(pretty: false)
                    row.interactionSessionID = projected.sessionID
                    row.cardFaceJSON = try Self.phoneDisplayJSON(projected.face(answers: nil), encoder: encoder).serialize(pretty: false)
                }
            } catch {
                row.metadata = nil
                row.toolEvents = nil
                row.face = TranscriptRowFace(seat: TranscriptRowFace.plain(message).seat,
                    line: "This row could not be prepared for the phone.", failed: true, detail: String(describing: error))
            }
            page.messages.append(row)
        }
        return (page, revision)
    }

    private nonisolated static func phoneToolEvent(_ row: ChatMessage, seq: Int) -> ToolEvent? {
        guard row.role == "tool", row.runId != nil, row.metadata?.kind == "tool_use",
              let rawName = row.metadata?.toolName else { return nil }
        let name = ToolNameAliases.shown(rawName, inputJSON: row.metadata?.inputJSON).name
        let output = row.metadata?.resultSummary.flatMap { try? JSONValue.parse(Data($0.utf8)) }
        let outcome = output.map { ToolResult($0).recordedActivityVerdict.wireValue } ?? "unknown"
        let detail = output.map { [ChatToolOutcome.explanation($0), ChatToolOutcome.remedy($0)].compactMap { $0 }.joined(separator: " · ") }
        let step = row.metadata?.inputJSON.flatMap { try? JSONValue.parse(Data($0.utf8)) }
            .flatMap { MacChatTurnActivityBoundary.sanitized(ToolNameAliases.stepWords(rawName, input: $0)) }
        return ToolEvent(name: name, seq: seq,
            activity: ToolActivityPresentation.finished(name, outcome: outcome, detail: detail, title: step),
            outcome: outcome, resultDetail: detail)
    }

    private nonisolated static func phoneDisplayJSON<Value: Encodable>(_ value: Value, encoder: JSONEncoder) throws -> JSONValue {
        let object = try JSONValue.parse(encoder.encode(value))
        return object.mapStrings(TurnSecretRedactor.redactText)
    }

    private nonisolated static func phoneDisplayCopy<Value: Codable>(_ value: Value) throws -> Value {
        let data = try phoneDisplayJSON(value, encoder: JSONEncoder()).serializedData(pretty: false)
        return try JSONDecoder().decode(Value.self, from: data)
    }

    @concurrent
    private func mobileTranscriptFaces(_ messages: [ChatMessage], folds: [TranscriptsFacade.PhoneToolFold],
                                       receiptTitle: String?) async -> [String: TranscriptRowFace] {
        let presentation = transcripts.presentation
        var faces = Dictionary(messages.map {
            ($0.id, TranscriptRowFace.read($0, receiptTitle: receiptTitle))
        }, uniquingKeysWith: { first, _ in first })
        for fold in folds {
            let copy = await presentation.prepareSnapshot("headline:" + fold.id,
                input: ChatShellToolSummary.headlineInput(count: fold.count, failed: fold.failed, needsYou: fold.needsYou))
            for id in fold.selectedIDs where faces[id]?.asks != true && faces[id]?.receipt == nil {
                faces[id]?.headline = copy.copyWords()
            }
        }
        let copies = await presentation.copies(messages.map { "detail:" + $0.id })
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
        approvals: Result<[ApprovalRequest], Error>, inbox: Result<[InboxItemRecord], Error>
    ) {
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
        return (board.overview!, board.deskState?.items, approvals, board.inbox)
    }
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
            outcome.failure = outcome.failure.map { FaceActRouter.redacted($0, act: .pageAct(request)) }
            return outcome
        } catch let error as PartCallError {
            return .interrupted(WireFailure(code: error.code, message: error.message, cause: nil, effects: .none))
        }
    }
    func decidePhoneApproval(id: String, decision: String, device: String) async throws -> ApprovalRecord {
        let provenance = ApprovalResolutionProvenance.signedIOS(clientID: device, decidedBy: "ios_signed_operator")
        let resolved = try await self.ports.backgroundWork.approvals.resolveApproval(id: id, decision: decision, provenance: provenance,
            turn: provenance.resolvingTurn(dataRoot: dataRoot))
        _ = await settle { await self.desk.refreshPage() }
        return resolved
    }

    @MainActor func answerPhoneInteraction(_ fields: [String: String], device: String) async throws -> [String: String] {
        if fields["action"] == "open", let item = fields["itemID"], fields.count == 2 {
            let pointer = try await InlineInteractionDelivery.pointer(id: item, dataRoot: self.dataRoot)
            return ["status": "ok", "ok": "true", "sessionID": pointer.sessionID]
        }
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
        try await memory.proposals(status: "pending").filter { proposal in
            MemoryRecordDisclosurePolicy.classify(personaID: proposal.personaId, status: "active", lifecycle: nil,
                tags: nil, metadata: proposal.metadata)?.permits(surface: "ios", personaID: nil) == true
        }.map(MemoryProposalRecord.init)
    }
    func mobileToolCatalog() async throws -> [MobileToolCatalogRecord] {
        let native = MobileToolCatalog.records(from: try await self.tools.loadCatalog())
        let root = self.dataRoot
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
        if let category = macControlGateCategory(forAction: action.nativeAction), category == "shell" || category == "file_ops" {
            let policy = try await self.trust.load()
            guard policy.macControlPolicy?.remoteFromIosAllowed == true,
                  policy.filePolicy?.outsideWorkspaceDefault == "allow"
                    || TrustAccessModeCapabilityCatalog.posture(policy) == .fullMac else {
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
                return ["status": "error", "message": "Volume must be between \(MacVolumeRequest.percentLimitsText)."]
            }
            body.removeValue(forKey: "action")
            body.removeValue(forKey: "value")
            body["level"] = level
        }
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        var context = MacOperationContext(dataRoot: self.dataRoot)
        if action == .writeFile { context.phoneWriteAppend = payload["append"].flatMap(Bool.init) }
        let receipt = try await ports.deviceSyncPlatform.runMacControl(path: action.path, bodyData: bodyData,
                                                     turn: turn, context: context)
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
