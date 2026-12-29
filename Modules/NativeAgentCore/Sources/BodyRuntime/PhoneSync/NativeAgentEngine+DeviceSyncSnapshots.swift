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
// Blueprint: | `NativeAgentEngine+DeviceSyncSnapshots.swift` | Read the saved rows the phone is owed, what its pages are made of, and its face actions |

extension NativeAgentEngine {
    @concurrent func phoneRecords(_ rows: [Int], of reading: TranscriptsFacade.PhoneReading) async throws
        -> [(row: ChatMessageRecord, read: [PhoneSources.Source: String]?)] {
        let read = try await transcripts.readPhoneRows(rows, of: reading), session = reading.session
        guard !read.messages.isEmpty else { return [] }
        let files: [String] = read.messages.flatMap { message in
            let attached = message.metadata?.attachments?.compactMap(\.path) ?? []
            let removed = message.metadata?.undoSteps?.filter(\.trashed) ?? []
            return attached + removed.flatMap(UndoState.places)
        }
        let sources = await phoneSources(sends: read.messages.contains(where: AgentMessageStanding.mentionsSend),
                                         views: read.messages.flatMap { $0.metadata?.views ?? [] }, cards: read.messages, files: files, in: session)
        let messages = read.messages
        let deliveries = Set(messages.compactMap(\.metadata?.answersDelivery)).filter { $0.hasPrefix("return:") }
        let asks = await asksAnswered(by: deliveries).compactMapValues { $0 }
        return messages.map { message in
            let ask = message.metadata?.answersDelivery.flatMap { asks[$0] }
            var drawn = PhoneRow.draw(message, as: Self.phoneMessageID(message.id), root: dataRoot, from: sources, answering: ask)
            if let retry = reading.positions.retry, message.id == retry.answer, drawn.read != nil {
                drawn.row.retryQuestion = Self.phoneMessageID(retry.question)
            }
            return drawn
        }
    }

    @concurrent func phoneSources(of rows: [(at: Int, drawn: PhoneSources.Drawn)], in reading: TranscriptsFacade.PhoneReading) async throws
        -> PhoneSources {
        var views: Set<ShownView> = [], files: Set<String> = [], cards: [Int] = []
        var sends = false
        for row in rows {
            for source in row.drawn.read.keys {
                switch source {
                case .title: break
                case .send: sends = true
                case .card: cards.append(row.at)
                case .view(let view): views.insert(view)
                case .file(let path): files.insert(path)
                }
            }
        }
        let shown = cards.isEmpty ? [] : try await transcripts.readPhoneRows(cards, of: reading).messages
        return await phoneSources(sends: sends, views: Array(views), cards: shown, files: Array(files), in: reading.session)
    }

    @concurrent private func phoneSources(sends: Bool, views: [ShownView], cards: [ChatMessage], files: [String], in session: String) async -> PhoneSources {
        PhoneSources(sends: sends ? try? AgentMessageStanding.words(in: session, root: dataRoot) : [:], titles: await phoneDeskTitles(),
                     views: await panes.drawings(session: session, views: views), cards: cards, files: files)
    }

    @MainActor func phoneDeskTitles() async -> [String: String]? {
        let page = await desk.loadPage()
        return page.board?.deskState == nil ? nil : page.out.titles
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
        let approvals = board.waiting.approvals.map { records in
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
        return (board.overview!, board.deskState?.items, approvals, board.waiting.inbox)
    }
    @MainActor func pageFaces() async -> [String: PartFaceSnapshot] {
        async let memories = self.phoneMemoryPages.standing(page: "memories")
        var snapshots = await self.pages.standingPages(except: ["memories"])
        snapshots["memories"] = await memories
        if let inbox = snapshots["inbox"] { snapshots["inbox"] = await phoneInbox(inbox) }
        return snapshots
    }
    @MainActor func faceOutcome(page: String, row: String, action: String, value: String?, values: [String: PartFace.Value]?,
                                       formRevision: String?, device: String,
                                       expecting: PartFace.Call, operation: UUID, undoOf: UUID?, checking: Bool,
                                       shown: ShownRequest?) async throws -> FaceActOutcome {
        let pages = page == "memories" || page.hasPrefix("memories/") ? self.phoneMemoryPages : self.pages
        if checking {
            let read = await pages.reconcile(page: page, row: row, value: value, values: values, expecting: expecting, operation: operation)
            return await decided(read, by: expecting, operation: operation)
        }
        do {
            var outcome = try await pages.actOutcome(page: page, row: row, action: action, value: value, values: values,
                                              formRevision: formRevision,
                                              door: "phone", device: device, expecting: expecting, operation: operation, undoOf: undoOf,
                                              shown: shown)
            outcome = await decided(outcome, by: expecting, operation: operation)
            let request = PageActRequest(page: page, row: row, action: action,
                                         value: values.map(PartFace.Value.object) ?? value.map(PartFace.Value.string),
                                         expectedRevision: formRevision, expectedCall: expecting)
            outcome.failure = outcome.failure.map { FaceActRouter.redacted($0, act: .pageAct(request)) }
            return outcome
        } catch let error as PartCallError {
            return .interrupted(WireFailure(code: error.code, message: error.message, cause: nil, effects: .none))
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

        var written = result["output"] as? [String: Any]
        if action == .spotlight, let files = written?["files"] as? [[String: Any]] {
            written?["results"] = files.compactMap { $0["path"] as? String }
        }
        let nestedOutput = written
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
