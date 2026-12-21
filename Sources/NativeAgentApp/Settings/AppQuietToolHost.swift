import BodyRuntime
import MacNerves
import ProviderRouting
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import MindCore
import PersistenceCore
import DeskCore
// Blueprint: | `AppQuietToolHost.swift` | `AppQuietToolHost`: `inboxFence`, `inbox`, `provider` |

@MainActor final class AppQuietToolHost: AppQuietSettingsHost, QuietToolHost {
    private let inboxTurn: Turn?
    let face: BodyFacePresentation?

    override init(_ appModel: AppModel) {
        inboxTurn = nil
        face = nil
        super.init(appModel)
    }

    init(_ appModel: AppModel, face: BodyFacePresentation, inboxTurn: Turn? = nil) {
        self.face = face
        self.inboxTurn = inboxTurn
        super.init(appModel, presentation: face)
    }

    private init(_ appModel: AppModel, inboxTurn: Turn, face: BodyFacePresentation?) {
        self.face = face
        self.inboxTurn = inboxTurn
        super.init(appModel, presentation: face)
    }

    var activeChatSessionId: String { face == nil ? appModel.activeChatSessionId : face?.scene?.selectedSession ?? "" }
    var doctorItemReads: [String] { appModel.engine.doctor.findingItems }
    func pageRead(_ page: QuietToolPage, turn: Turn) async -> [JSONValue] {
        await QuietSelfAdminRender.pageRead(for: QuietPage(value: page), appModel: appModel, turn: turn, face: face)
    }
    func readDocument(_ subject: DocumentSubject, surface: String) async throws -> String {
        try await appModel.engine.readDocument(subject: subject, surface: surface)
    }
    func pageBody(page: String, item: String, offset: Int, turn: Turn) async throws -> String? {
        let pages = appModel.engine.pages
        let document = try await pages.hasBody(page: page, item: item)
        let structured: Bool
        if document { structured = false }
        else { structured = try await pages.hasItem(page: page, item: item) }
        guard document || structured else { return nil }
        guard let envelope = turn.envelope else {
            throw PartCallError(code: "read_origin_missing", message: "A page read needs its originating turn envelope.")
        }
        let tools = appModel.engine.tools
        let reading: @Sendable ([String]) -> Void = { sources in
            for source in sources { turn.peerSteering?.mark(dataRoot: turn.dataRoot, peer: source) }
        }
        if structured {
            guard offset >= 0 else { throw PartCallError(code: "invalid_cursor", message: "A collection offset must be nonnegative.") }
            let face = try await pages.readItem(page: page, item: item, cursor: offset == 0 ? nil : String(offset), reading: reading) { call in
                try await tools.pageRead(call, envelope: envelope, turn: turn)
            }
            let tableReadings = await appModel.engine.tableTextReadings(for: face, includeStandingTable: page == "desk")
            return face.text(door: true, page: page, tableReadings: tableReadings)
        }
        return try await pages.body(page: page, item: item, reading: reading, readUsing: { call in
            try await tools.pageRead(call, envelope: envelope, turn: turn)
        })
    }
    func pageItem(page: String, named: String) async -> (id: String, open: String?)? {
        await appModel.engine.pages.shownItem(page: page, named: named)
    }
    func pageItemText(page: String, item: String, rows: Bool, turn: Turn) async -> String? {
        await appModel.engine.pages.shownText(page: page, item: item, rows: rows) { sources in
            for source in sources { turn.peerSteering?.mark(dataRoot: turn.dataRoot, peer: source) }
        }
    }
    func composerState(sessionId: String, turn: Turn) async -> [String: JSONValue] {
        if let face {
            do { return try await BodyQuietChatCommands(face: face).composerState(sessionID: sessionId, turn: turn) }
            catch { return ["status": .string("error"), "reason": .string("composer_read_failed"), "detail": .string(error.localizedDescription)] }
        }
        return ["status": .string("error"), "reason": .string("composer_unavailable"),
                "detail": .string("The window's composer is unavailable; its draft has not been read.")]
    }
    func runComposer(
        verb: String, value: String, choice: String, sessionId: String, attachments: [URL], reachesUser: Bool,
        turnSessionId: String, turn: Turn
    ) async -> QuietComposerOutcome {
        if let face {
            return await BodyQuietChatCommands(face: face).runComposer(verb: verb, value: value, choice: choice, sessionID: sessionId,
                attachments: attachments, reachesUser: reachesUser, turnSessionID: turnSessionId, turn: turn)
        }
        if ["set_draft", "send", "open_card", "close_card", "set_page", "show_pane", "hide_pane"].contains(verb) {
            return .refuse(verb, "composer_unavailable", "The window's composer is unavailable. Its draft was not read or changed.")
        }
        return await QuietComposerCommands.run(
            verb: verb, value: value, choice: choice, sessionId: sessionId,
            reachesUser: reachesUser, turnSessionId: turnSessionId, appModel: appModel, turn: turn
        )
    }
    func runChatSession(verb: String, input: [String: JSONValue], reachesUser: Bool, turn: Turn) async -> JSONValue {
        if let face { return await BodyQuietChatCommands(face: face).runSession(verb: verb, input: input, reachesUser: reachesUser, turn: turn) }
        return await ChatSessionCommands.run(verb: verb, input: input, reachesUser: reachesUser, appModel: appModel, turn: turn)
    }
    func composerFence(verb: String, value: String, sessionId: String, reachesUser: Bool, turnSessionId: String, turn: Turn)
        async -> QuietComposerOutcome? {
        if let face {
            return await BodyQuietChatCommands(face: face).composerFence(verb: verb, value: value, sessionID: sessionId,
                reachesUser: reachesUser, turnSessionID: turnSessionId, turn: turn)
        }
        return QuietComposerCommands.fence(verb: verb, value: value, sessionId: sessionId, reachesUser: reachesUser,
                                   turnSessionId: turnSessionId, appModel: appModel, turn: turn).refusal
    }
    func chatSessionFence(verb: String, input: [String: JSONValue], reachesUser: Bool, turn: Turn) async -> JSONValue? {
        if let face { return await BodyQuietChatCommands(face: face).sessionFence(verb: verb, input: input, reachesUser: reachesUser, turn: turn) }
        if case .failure(let refusal) = ChatSessionCommands.fence(verb: verb, input: input, reachesUser: reachesUser, appModel: appModel, turn: turn) {
            return refusal.json
        }
        return nil
    }
    func verbFence(tool: String, verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue? {
        switch (tool, verb) {
        case ("upkeep", _):
            do {
                if try await prepareUpkeep(verb: verb, input: input, turn: turn) != nil { return nil }
            } catch { return NativeAgentEngine.prepareRefusal(error, verb: verb) }
            return await appModel.engine.pageVerbFence(verb, input: input, surface: turn.envelope?.surface)
        case ("connections", _): return await connectionsFence(verb: verb, input: input, turn: turn)
        case ("provider", _):
            do {
                _ = try await prepareProvider(verb: verb, input: input, turn: turn)
                return nil
            } catch { return NativeAgentEngine.prepareRefusal(error, verb: verb) }
        default: return nil
        }
    }

    private func prepareUpkeep(verb: String, input: [String: JSONValue], turn: Turn) async throws
        -> (@MainActor () async -> (ok: Bool, detail: String, fields: [String: JSONValue]))? {
        let retry = " Read \(AppToolExecutor.doorDoctor) to see what is wrong, then try again."
        switch verb {
        case "backup_restore":
            let backup: BackupRecord
            switch await AppToolExecutor.quietBackupRestoreTarget(input, dataRoot: appModel.engine.trust.dataRoot) {
            case .success(let target): backup = target
            case .failure(let failure): throw QuietArgumentRefusal(failure.refusal)
            }
            return { [self] in
                let outcome = await appModel.restoreBackup(backup)
                if case .failed(let detail) = outcome { return (false, detail + retry, [:]) }
                if turn.personAct == nil {
                    _ = await BodyDecidedRow.record(turn: turn, requester: "Full Mac", tool: "backup.restore \(backup.id)",
                                                       sessionID: input["__session_id"]?.scalarText,
                                                       dataRoot: appModel.engine.dataRoot)
                }
                switch outcome {
                case .saved(let detail): return (true, detail, ["id": .string(backup.id)])
                case .stagedWithoutRestart(let detail), .failed(let detail):
                    return (false, detail, ["id": .string(backup.id), "effects": .string("partial")])
                }
            }
        case "trust_ask_grant":
            let targets = try Self.grantTargets(input).get()
            return { [self] in
                do { return try await askGrants(targets) }
                catch { return (false, error.localizedDescription, ["effects": .string("unknown")]) }
            }
        case "trust_grant_settings":
            let gate = try Self.grantSettingsTarget(input).get()
            return {
                if let failure = await SystemPermissionPreflight.openSettings(gate) { return (false, failure, [:]) }
                return (true, "System Settings is open at \(gate.displayName). Opening it granted nothing.", [:])
            }
        default: return nil
        }
    }
    func runUpkeep(verb: String, input: [String: JSONValue], turn: Turn) async -> (ok: Bool, detail: String, fields: [String: JSONValue]) {
        let retry = " Read \(AppToolExecutor.doorDoctor) to see what is wrong, then try again."
        do {
            if let effect = try await prepareUpkeep(verb: verb, input: input, turn: turn) { return await effect() }
        } catch {
            var refusal = NativeAgentEngine.prepareRefusal(error, verb: verb).objectValue ?? [:]
            return (false, refusal.removeValue(forKey: "detail")?.stringValue ?? "", refusal)
        }
        switch verb {
        case "support_report":
            switch await appModel.loadSupportDiagnostics() {
            case .loaded(let report, _):
                return (true, """
                    Support report: \(report.app) \(report.version), health \(report.doctorStatus ?? "unknown"), made \(report.generatedAt). A file to send \
                    the developer: export.bundle {support:true}.
                    """,
                        ["report": (try? JSONValue.fromEncodable(report)) ?? .null])
            case .unavailable(let detail): return (false, detail, [:])
            }
        case "export_bundle":
            let support = input["support"] == .bool(true)
            switch await appModel.createProductionExport(support: support) {
            case .verified(let export):
                return (true, "\(support ? "Support bundle" : "Export") created and verified at \(export.path).",
                        ["path": .string(export.path), "id": .string(export.id), "size_bytes": .int(Int64(export.sizeBytes ?? 0))])
            case .failed(_, let detail): return (false, "\(support ? "Support bundle" : "Export") failed: \(detail)." + retry, [:])
            }
        case "backup_now":
            let result = await appModel.createBackup(reason: "upkeep backup_now")
            switch result {
            case .created(let backup, let message):
                return (true, message, ["id": .string(backup.id), "created_at": .string(backup.createdAt)])
            case .failed(let message): return (false, message, [:])
            }
        case "quiet_hours":
            if input["read"] == .bool(true) {
                do {
                    guard let set = try TurnQuietHoursWindow.checkedRead(dataRoot: appModel.engine.dataRoot) else {
                        return (true, "No quiet hours are set.", ["set": .bool(false)])
                    }
                    return (true, "Quiet hours are \(set.startHour):00 to \(set.endHour):00 local time.",
                            ["set": .bool(true), "start": .int(Int64(set.startHour)), "end": .int(Int64(set.endHour))])
                } catch { return (false, error.localizedDescription, [:]) }
            }
            var window: TurnQuietHoursWindow?
            if input["clear"] != .bool(true) {
                guard case .int(let start)? = input["start"], case .int(let end)? = input["end"],
                      let stated = TurnQuietHoursWindow(startHour: Int(start), endHour: Int(end)) else {
                    return (false, "Quiet hours need start and end as distinct local whole hours from 0 through 23.", ["effects": .string("none")])
                }
                window = stated
            }
            do { try TurnQuietHoursWindow.write(window, dataRoot: appModel.engine.dataRoot) }
            catch { return (false, error.localizedDescription, ["effects": .string("none")]) }
            guard let window else { return (true, "Quiet hours are cleared. Notices are no longer held for a window.", ["changed": .bool(true)]) }
            return (true, "Quiet hours are \(window.startHour):00 to \(window.endHour):00 local time. Notices are held until the window ends; "
                    + "failure notices and delivery the user asks for by channel still come through.",
                    ["start": .int(Int64(window.startHour)), "end": .int(Int64(window.endHour))])
        case "embeddings_pause":
            let download = EmbeddingModelDownloadController.shared
            guard download.status.running else {
                return (true, "Nothing to pause: the memory-search model is not downloading (\(download.status.phase)).", ["changed": .bool(false)])
            }
            download.cancel()
            return (true, "Paused the memory-search model download. embeddings_resume picks it up where it stopped.", ["changed": .bool(true)])
        case "embeddings_resume":
            let download = EmbeddingModelDownloadController.shared
            guard !download.status.running, !download.activating else {
                return (true, "Already running: \(download.status.phase).", ["changed": .bool(false)])
            }
            download.start(createOnly: false)
            return (true, "Checking and resuming the memory-search model download. \(AppToolExecutor.doorDoctor) shows its progress.", ["changed": .bool(true)])
        case "spotlight_reindex":
            let outcome = await MemorySpotlightReindexOperation.run(dataRoot: appModel.engine.dataRoot)
            if case .indexed = outcome { return (true, outcome.userMessage, [:]) }
            return (false, outcome.agentMessage, [:])
        case "activity_wipe":
            let activity = appModel.engine.activityWatch
            let removed: Int
            switch await activity.wipeAll() {
            case .deleted(let rows): removed = rows
            case .failed(let message):
                return (false, message + " Deletion could not be confirmed." + retry, [:])
            }
            if turn.personAct == nil {
                BodyDecidedRow.post(turn: turn, requester: "Full Mac", tool: "history.clear",
                                       sessionID: input["__session_id"]?.scalarText,
                                       dataRoot: appModel.engine.dataRoot)
            }
            return (true, "Deleted all recorded activity (\(removed) spans). Recording settings are kept, "
                + "so if capture is on it keeps going.", ["removed_rows": .int(Int64(removed))])
        default:
            if let trust = await runTrustSettingsUpkeep(verb: verb, input: input) { return trust }
            return await appModel.engine.pageVerb(verb, input: input, surface: turn.envelope?.surface)
        }
    }
}


extension AppQuietToolHost: QuietInboxHost {
    var inboxDataRoot: URL { appModel.engine.inbox.dataRoot }
    var interactionSource: String { InlineInteractionDelivery.source }
    func interactionForInboxItem(_ id: String, dataRoot: URL) async throws -> InlineInteraction? {
        let pointer = try await InlineInteractionDelivery.pointer(id: id, dataRoot: dataRoot)
        return try await appModel.engine.interactions.interaction(id: pointer.interactionID, sessionID: pointer.sessionID)
    }
    func readInbox() async throws -> [InboxItemRecord] { try await appModel.engine.inbox.list() }
    func inboxPresentation(_ item: InboxItemRecord) -> (hidden: Bool, linkedApproval: Bool, actions: [InboxActionRecord]) {
        (item.isHiddenFromDefaultInbox, item.hasLinkedApproval, item.isHiddenFromDefaultInbox ? [] : item.actions)
    }
    func performInboxAction(_ id: String, action: String, quiet: Bool, dataRootOverride: URL?, turn: Turn) async throws {
        if let face {
            try await InboxCardActions.perform(id, action: action, quiet: quiet,
                dataRootOverride: dataRootOverride, turn: turn,
                effects: BodyInboxCardActionEffects(engine: appModel.engine, call: { try await face.call($0) }, renderer: face.connection))
            return
        }
        try await InboxCardActions.perform(id, action: action, quiet: quiet,
            dataRootOverride: dataRootOverride, turn: turn,
            effects: AppInboxCardActionEffects(engine: appModel.engine))
    }
    func withdrawApproval(id: String, decidedBy: String) async throws {
        guard let turn = inboxTurn else {
            throw ToolFailureError("Inbox withdrawal has no invoking turn. Nothing was withdrawn.",
                effects: .none, owner: "inbox", code: "inbox_turn_unavailable")
        }
        _ = try await ApprovalExecution.app()
            .resolveApproval(id: id, decision: "cancel", provenance: .local(decidedBy: decidedBy), turn: turn)
    }
    func resolveApproval(id: String, decision: String, provenance: ApprovalResolutionProvenance) async throws -> ApprovalRecord {
        guard let turn = inboxTurn else {
            throw ToolFailureError("The approval has no invoking turn. Nothing was answered.", effects: .none,
                owner: "approval " + id, code: "approval_identity_required")
        }
        let record = try await ApprovalExecution.app().resolveApproval(id: id, decision: decision, provenance: provenance,
            turn: turn)
        await appModel.engine.approvals.refresh()
        return record
    }
    func runCardControl(id: String, sessionID: String, choice: String?) async throws {
        guard let face else { throw FaceWireError.disconnected }
        guard let card = try await appModel.engine.interactions.interaction(id: id, sessionID: sessionID) else {
            throw PartCallError(code: "card_unavailable", message: "This request has no saved interaction.")
        }
        let answer = CardAnswer(identity: .init(card: id, session: sessionID, revision: card.revision),
            choice: choice ?? "begin", fields: [:], secrets: [:])
        switch try await face.act(.answerCard(answer)) {
        case .card(let result): if let failure = result.failure { throw failure }
        case .failed(let issue), .refused(let issue): throw issue
        default: throw FaceWireError.invalidFeedOrder
        }
    }
    func inboxFence(verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue? {
        await quietInboxFence(verb: verb, input: input, turn: turn)
    }
    func inbox(verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue {
        await AppQuietToolHost(appModel, inboxTurn: turn, face: face).quietInbox(verb: verb, input: input, turn: turn)
    }
    func refreshInboxSurfaces() async {
        _ = await appModel.refreshForSidebarItem(.activity)
        await NativeAgentEngine.liveDeviceSync.engine.writeSnapshots()
    }

    func inboxActDescription(_ item: InboxItemRecord, action: String) -> String {
        if action == "repair" { return "Repaired and archived the note." }
        if item.source == InlineInteractionDelivery.source {
            switch action {
            case "reject", "deny": return "Declined the card (Not now)."
            case "act": return "Opened the card's conversation on the Mac."
            default: return "Selected the card's choice: \(item.actions.first { $0.id == action }?.label ?? action)."
            }
        }
        switch InboxCardActions.resolvePrimaryAction(for: item) {
        case .openApprovals: return "Marked the note read; its approvals wait on the Approvals page. The user's screen was not moved."
        case .chatDraft: return "Marked the note read. Its action only drafts a chat message for the user, so nothing was put in their composer."
        case .chatSpoken: return "Posted the note into chat as your message and marked it read. The user's screen was not moved."
        case .diskCleanup: return "Moved the disk offenders to the Trash; the note now shows the result."
        case .unresolved(let reason): return reason
        }
    }

}

extension AppQuietToolHost {
    func provider(verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue {
        let effect: @MainActor () async -> JSONValue
        do { effect = try await prepareProvider(verb: verb, input: input, turn: turn) }
        catch { return NativeAgentEngine.prepareRefusal(error, verb: verb) }
        return await effect()
    }

    private func prepareProvider(verb: String, input: [String: JSONValue], turn: Turn) async throws -> @MainActor () async -> JSONValue {
        let appModel = self.appModel
        return try await ProvidersFacade.prepareQuietProvider(
            verb: verb, input: input, dataRoot: appModel.engine.dataRoot, turn: turn,
            refresh: {
                switch await appModel.engine.providers.refreshSettings(refreshCatalog: true, cause: UserFacingError.cause) {
                case .loaded(let snapshot):
                    let failed = snapshot.catalog?.catalogFreshness == ModelCatalogFreshness.staleAfterFailedRefresh.rawValue
                    return (snapshot.providers, snapshot.catalogError ?? (failed ? snapshot.catalog?.catalogNote ?? "a model list was not fetched" : nil))
                case .failed(let detail): return ([], detail)
                }
            }, cancelRefresh: { await appModel.engine.providers.cancelCatalogRefresh() },
            list: { try await appModel.engine.providers.list().providers },
            test: { try await appModel.engine.providers.testProvider($0) },
            authMode: {
                let mode = ProviderAuthModePicker(
                    advertisedModes: $0.auth_modes, savedMode: $0.auth_mode)
                return (mode.canSave, mode.selectedMode)
            },
            configure: { try await appModel.engine.configureProvider($0, apiKey: nil, authMode: $1, defaultModel: $2) },
            reload: { _ = await appModel.loadProvidersForChat() },
            disconnect: {
                let outcome = await appModel.disconnectProvider($0)
                return (outcome.ok, outcome.ok ? outcome.detail : UserFacingError.forAgent(outcome.detail, cause: outcome.cause))
            })
    }
}
