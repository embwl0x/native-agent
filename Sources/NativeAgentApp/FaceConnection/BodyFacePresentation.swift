import BodyRuntime
import CoreFoundation
import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `BodyFacePresentation.swift` | Connection-bound tool presentations and applied-frame page screenshots |

@MainActor
struct BodyFacePresentation: QuietToolPresentationPort {
    private static var attachedConnection: UUID?
    private static var reportedScene: SceneReport?
    let connection: UUID
    let model: AppModel

    static func connect(_ connection: UUID) { attachedConnection = connection; reportedScene = nil }
    static func disconnect(_ connection: UUID?) {
        if attachedConnection == connection { attachedConnection = nil; reportedScene = nil }
    }
    static func require(_ connection: UUID, model: AppModel) throws -> Self {
        guard attachedConnection == connection else { throw FaceWireError.disconnected }
        return Self(connection: connection, model: model)
    }
    static func current(model: AppModel) throws -> Self {
        guard let connection = attachedConnection else { throw FaceWireError.disconnected }
        return try require(connection, model: model)
    }
    static func report(_ scene: SceneReport) throws {
        guard attachedConnection == scene.connection else { throw FaceWireError.disconnected }
        reportedScene = scene.mounted ? scene : nil
    }
    var scene: SceneReport? { Self.attachedConnection == connection ? Self.reportedScene : nil }
    static var isMounted: Bool { reportedScene != nil }
    var isConnected: Bool { Self.attachedConnection == connection }
    var pages: [QuietToolPage] { get async throws { try await AppQuietToolPresentation().pages } }
    var currentPage: QuietToolPage? { scene?.destination.flatMap { QuietPages.page(named: $0.page)?.value } }
    var visiblePageInput: [String: JSONValue]? {
        guard let target = scene?.destination else { return nil }
        var fields: [String: JSONValue] = ["page": .string(target.page)]
        if let item = target.item { fields["item"] = .string(item) }
        return fields
    }
    func page(named raw: String) async -> (page: QuietToolPage?, pages: [QuietToolPage], failure: ToolFailureError?) {
        await QuietPages.ownerPage(named: raw, appModel: model)
    }
    func call(_ request: FaceCall) async throws -> FaceReply {
        guard Self.attachedConnection == connection else { throw FaceWireError.disconnected }
        return try await model.engine.faceActs.call(request, renderer: connection)
    }
    func present(_ request: FaceCall) async throws {
        try BodyInboxCardActionEffects.requirePresentation(try await call(request))
    }
    func act(_ request: FaceAct) async throws -> FaceActReply {
        guard Self.attachedConnection == connection else { throw FaceWireError.disconnected }
        return try await model.engine.faceActs.handle(request, renderer: connection)
    }
    func contextReceiptRead(input: [String: JSONValue]) async -> JSONValue {
        if input["session_id"]?.scalarText?.isEmpty == false || input["__session_id"]?.scalarText?.isEmpty == false {
            return await AppQuietToolPresentation().contextReceiptRead(input: input)
        }
        guard let session = scene?.composerSession else {
            return AppToolExecutor.failure("composer_unmounted", "Open the conversation's composer before reading its receipt.")
        }
        var fields = input
        if fields["session_id"] == nil { fields["session_id"] = .string(session) }
        return await AppQuietToolPresentation().contextReceiptRead(input: fields)
    }
    func agentViewRead(input: [String: JSONValue]) async -> JSONValue {
        if input["session_id"]?.scalarText?.isEmpty == false { return await AppQuietToolPresentation().agentViewRead(input: input) }
        guard let session = scene?.selectedSession else {
            return AppToolExecutor.failure("conversation_unavailable", "Choose a conversation before reading its Agent view.")
        }
        var fields = input
        if fields["session_id"] == nil { fields["session_id"] = .string(session) }
        return await AppQuietToolPresentation().agentViewRead(input: fields)
    }

    func composerPresentation(verb: String, value: String, choice: String, made: MadeAsk? = nil, callerTurn: String) async -> QuietComposerOutcome? {
        let request: FaceCall
        switch verb {
        case "open_card": request = .openComposerCard(name: value)
        case "close_card": request = .closeComposerCard
        case "set_page":
            let key = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let page: String
            let item: String?
            if key != "knowledge",
               let home = QuietComposerCommands.tabs[key], let door = SidebarItem.doorPage(home.page) {
                page = door; item = home.tab
            } else { page = value; item = choice.isEmpty ? nil : choice }
            let conversation = key == "chat" ? item : nil
            request = .navigate(.init(destination: .init(page: page, item: conversation == nil ? item : nil, session: conversation, message: nil),
                policy: .quiet, observeLanding: true))
        case "show_pane": request = .showWorkPane(tab: value, reference: choice.isEmpty ? nil : choice, made: made, turn: callerTurn)
        case "hide_pane": request = .hideWorkPane
        default: return nil
        }
        do {
            if made != nil {
                try await model.engine.faceActs.prepareMake()
                _ = try await model.engine.face.flush(sink: connection)
            }
            let reply = try await call(request)
            if case .refused(let refusal) = reply { return .refuse(verb, refusal.code, refusal.message) }
            if case .workPane(let pane) = reply {
                guard verb == "show_pane" else { return .done(verb, "I closed the Work pane.") }
                guard value == "make", !choice.isEmpty else {
                    let visible = pane.isVisible && pane.tab == value
                    var told = visible ? QuietComposerOutcome.done(verb, "The \(value) view is open on the Mac.")
                        : .done(verb, "I couldn't confirm the \(value) view is on screen.", status: "outcome_unknown")
                    told.paneVisible = visible
                    return told
                }
                guard let sight = pane.made else {
                    return .done(verb, "I couldn't confirm which piece is in view on the Mac.", status: "outcome_unknown")
                }
                var told = sight.state == .shown ? QuietComposerOutcome.done(verb, sight.words(asked: made))
                    : .refuse(verb, "piece_" + sight.state.rawValue, sight.words(asked: made), effects: .occurred)
                told.made = sight
                return told
            }
            try BodyInboxCardActionEffects.requirePresentation(reply)
            if verb == "show_pane" { return .done(verb, "I couldn't confirm the view is on screen.", status: "outcome_unknown") }
            var done = QuietComposerOutcome.done(verb, "The window confirmed the presentation.")
            if case .navigation(let receipt) = reply {
                done.detail = "The window accepted navigation."
                done.navigation = receipt
            }
            return done
        } catch { return .refuse(verb, "presentation_failed", error.localizedDescription, effects: .unknown) }
    }

    func pageScreenshot(input: [String: JSONValue], imageSink: LocalToolImage.Sink?) async -> JSONValue {
        let requested = input["page"]?.scalarText ?? ""
        let resolved = AppDoorNames.resolve(requested)
        let target: QuietToolPage?
        if resolved == "current" {
            if scene?.destination?.page == "agent_view",
               scene?.destination?.item == nil || scene?.destination?.item == "home" {
                target = QuietPages.drawOnly.first { $0.id == "home" }?.value
            } else {
                target = currentPage
            }
        }
        else { target = await page(named: resolved).page ?? QuietPages.drawOnly.first { $0.id == resolved }?.value }
        guard let target else { return AppToolExecutor.failure("page_unavailable", "Name an available page to render.") }
        let tabKey = (input["tab"]?.scalarText ?? "").lowercased()
        var tab: String?
        if !tabKey.isEmpty {
            let item = QuietPage(value: target).item
            let rail = SidebarItem.shellHome(for: item)?.parent ?? item
            guard let home = QuietComposerCommands.tabs[tabKey], home.page == rail else {
                let names = QuietComposerCommands.tabs.filter { $0.value.page == rail }.keys.sorted()
                return AppToolExecutor.failure("unknown_tab", names.isEmpty
                    ? "This page has no tabs; leave tab out to draw the whole page" + (rail == .desk ? ", the table included." : ".")
                    : "Choose one of this page's tabs: \(names.joined(separator: ", ")).")
            }
            tab = home.tab
        }
        var height = 860.0
        if let value = input["height"] {
            guard let supplied = value.scalarText.flatMap(Double.init), supplied.isFinite else {
                return AppToolExecutor.failure("invalid_height", "Screenshot height must be a finite number.")
            }
            height = min(max(supplied, 400), 2400)
        }
        let asked = (input["item"]?.scalarText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let selectionRevision = model.engine.desk.faceSelectionRevision
        let deskCapture: (selected: String?, face: PartFaceSnapshot)?
        if asked.isEmpty { deskCapture = nil }
        else {
            let item = QuietPage(value: target).item
            guard (SidebarItem.shellHome(for: item)?.parent ?? item) == .desk else {
                return AppToolExecutor.failure("page_item_unavailable", "Only a Desk item opens in a picture; for this page, name one of its tabs with tab.")
            }
            do { deskCapture = try await model.engine.deskCapture(opening: asked) }
            catch {
                let code = (error as? WireFailure)?.code ?? "render_failed"
                return AppToolExecutor.failure(code, NativeAppSecretRedactor.redactText(error.localizedDescription))
            }
        }
        let reader = UUID()
        let result: JSONValue
        do {
            var workPane: WorkPaneSnapshot?
            if let failure = await QuietPages.prepareOwnPage(target.id, appModel: model) { throw failure }
            let item = QuietPage(value: target).item
            let rail = SidebarItem.shellHome(for: item)?.parent ?? item
            let layout = model.engine.layout.availability
            _ = try layout.get()
            if tab == nil {
                switch rail {
                case .memories: tab = "memories"
                case .personality: tab = "personality"
                default:
                    tab = SidebarItem.shellHome(for: item)?.tab
                        ?? ShellRailTab.all(layout).first(where: { $0.page == rail })?.tabs.first?.key
                }
            }
            if rail == .diagnostics, let tab,
               ShellRailTab.all(layout).first(where: { $0.page == rail })?.tabs.contains(where: { $0.key == tab }) != true {
                throw PartCallError(code: "capture_tab_unavailable", message: "This Diagnostics tab is absent from the current layout.")
            }
            let nativePage = SidebarItem.doorPage(item)
            if rail == .chat {
                _ = try await model.engine.transcripts.readSessionIndex()
                await model.engine.transcripts.refreshNavigationIdentity()
                await model.engine.transcripts.deliverSessionFaces()
                guard let session = scene?.selectedSession, !session.isEmpty else {
                    throw PartCallError(code: "conversation_unavailable", message: "Choose a conversation before rendering Chat.")
                }
                switch await model.engine.providers.refreshSettings(refreshCatalog: false, cause: UserFacingError.cause) {
                case .loaded: break
                case .failed(let issue): throw PartCallError(code: "providers_unavailable", message: issue)
                }
                let choice = await model.engine.providers.refreshSession(session)
                if choice.choice == nil, let issue = choice.error { throw PartCallError(code: "chat_choice_unavailable", message: issue) }
                try await model.engine.providers.deliverFaces()
            } else if deskCapture == nil {
                let receipt = await model.refreshForSidebarItem(item)
                try Task.checkCancellation()
                guard receipt.failedEndpoints.isEmpty else {
                    throw PartCallError(code: "page_refresh_failed",
                        message: "Couldn't refresh " + item.rawValue + ": " + receipt.failedEndpoints.joined(separator: ", ") + ".")
                }
                let page = nativePage ?? target.id
                guard let reading = await model.engine.pages.refresh(page: page) else {
                    throw PartCallError(code: "page_unavailable", message: "The page has no registered body owner.")
                }
                if let failure = reading.error { throw failure }
                await model.engine.pages.flush()
            }
            let preparationPage = QuietPages.drawOnly.contains(where: { $0.id == target.id }) ? target.id : nativePage ?? target.id
            let inspector = try await model.engine.faceActs.preparePageCapture(page: preparationPage, tab: tab, reader: reader,
                renderer: connection, pageFace: deskCapture?.face)
            if rail == .chat, !QuietPages.drawOnly.contains(where: { $0.id == target.id }) {
                _ = try await BodySettingsPreferences.refreshPreferences(engine: model.engine,
                    keys: [WorkPaneSnapshot.Preferences.widthKey, WorkPaneSnapshot.Preferences.sidebarsHiddenKey])
                try await model.engine.settingsFeed.deliverFaces()
                _ = try await model.engine.face.flush(sink: connection)
                guard case .workPane(let pane) = try await call(.readWorkPane) else {
                    throw PartCallError(code: "capture_pane_unconfirmed", message: "The window did not supply its Work pane selection.")
                }
                workPane = pane
                try await model.engine.faceActs.prepareWorkPaneCapture(pane)
            }
            try await model.engine.settingsFeed.deliverFaces()
            let barrier = try await model.engine.face.flush(sink: connection)
            let request = PageRenderRequest(page: target.id, tab: tab, width: 1280, height: height,
                epoch: connection, barrier: barrier, workPane: workPane, pageFace: deskCapture?.face, inspector: inspector)
            let reply = try await call(.renderPage(request))
            guard case .rendered(let image) = reply else {
                try BodyInboxCardActionEffects.requirePresentation(reply)
                throw PartCallError(code: "render_reply_invalid", message: "The window returned no page image.")
            }
            if let failure = image.failure { throw failure }
            guard image.epoch == connection, image.appliedBarrier == barrier, let png = image.png,
                  image.pixelWidth > 0, image.pixelHeight > 0 else { throw FaceWireError.invalidFeedOrder }
            if deskCapture?.selected != nil, model.engine.desk.faceSelectionRevision != selectionRevision {
                result = AppToolExecutor.failure("desk_item_changed", "The Desk selection changed while \(asked) was being drawn; ask again.")
            } else {
                result = await Self.save(target, tab: tabKey, root: model.engine.dataRoot, image: image, png: png,
                    open: deskCapture?.selected.map { (asked, $0) }, sink: imageSink)
            }
        } catch {
            result = AppToolExecutor.failure("render_failed", error.localizedDescription)
        }
        await settle { @MainActor in
            await model.engine.pages.release(reader: reader)
        }
        return result
    }
    @concurrent private static func save(_ page: QuietToolPage, tab: String, root: URL, image: PageRenderResult, png: Data,
                                        open: (item: String, selected: String)?, sink: LocalToolImage.Sink?) async -> JSONValue {
        AppToolExecutor.pageScreenshotResult(page: page, tabKey: tab, dataRoot: root,
            rendered: (png, image.pixelWidth, image.pixelHeight), open: open, imageSink: sink)
    }
}

extension BodyFacePresentation {
    func upkeep(verb: String) async -> (ok: Bool, detail: String, fields: [String: JSONValue])? {
        do {
            switch verb {
            case "trust_workbench":
                let policy = try await model.engine.trust.load()
                guard policy.macControlPolicy != nil else { return (false, "Mac control policy is unavailable.", [:]) }
                try await present(.showMacControlWorkbench)
            case "settings_data_limits": try await present(.openBundledReference(name: "data-bounds"))
            case "settings_update":
                switch try await UpdateController.shared.request(.check, presentation: self) {
                case .acknowledged: break
                case .failed(let issue), .refused(let issue): throw issue
                default: throw FaceWireError.invalidFeedOrder
                }
            case "settings_copy_build_identity":
                try await present(.copyText(AppQuietSettingsHost.settingsBuildIdentity))
            case "trust_exclude_app":
                let reply = try await call(.chooseActivityExclusion(operation: UUID()))
                if case .cancelled = reply { return (true, "Exclusion cancelled; nothing changed.", ["changed": .bool(false)]) }
                guard case .exclusion(let exclusion) = reply, let exclusion, exclusion.confirmed else {
                    try BodyInboxCardActionEffects.requirePresentation(reply)
                    throw PartCallError(code: "exclusion_unconfirmed", message: "The window did not confirm an activity exclusion.")
                }
                let controller = model.engine.activityWatch
                switch await controller.addExclusion(bundleID: exclusion.bundleID) {
                case .saved(let bundleID, .deleted(let count)):
                    return (true, "Excluded \(bundleID); deleted \(count) recorded spans.", ["changed": .bool(true)])
                case .saved(_, .failed(let message)):
                    return (false, message, ["changed": .bool(true), "effects": .string("partial")])
                case .unconfirmed(let message):
                    throw PartCallError(code: "exclusion_unconfirmed", message: message)
                }
            default: return nil
            }
            return (true, "The window confirmed the presentation.", [:])
        } catch { return (false, error.localizedDescription, ["effects": .string("unknown")]) }
    }
}
