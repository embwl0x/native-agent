import AppKit
import BodyRuntime
import SenseCore
import MindCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import ProviderRouting
import UniformTypeIdentifiers
// Blueprint: | `BodyPlatformActHandler.swift` | Renderer lifetime and platform Face dispatch including settings, updates, notifications and cards |

@MainActor
final class BodyPlatformActHandler: FaceActHandler {
    weak var appModel: AppModel?
    let engine: NativeAgentEngine
    private let followHistory: BodyFollowHistory
    private var cards: BodyCardActions?
    private lazy var services = BodyFaceServices(engine: engine)
    private var palette: BodyFacePalette?
    private var composerObservations: [UUID: Task<Void, Never>] = [:]
    private var returns: NotificationCenter.ObservationToken?
    var meetingDay = false

    private func cardActions() throws -> BodyCardActions {
        if let cards { return cards }
        let model = try requireModel()
        let target = try BodyFacePresentation.current(model: model)
        let cards = BodyCardActions(engine: engine, controls: AppInlineInteractionControlPort(appModel: model, renderer: target.connection),
            call: { [weak self] request in
                guard let self else { throw FaceWireError.disconnected }
                return try await self.engine.faceActs.call(request, renderer: target.connection)
            }, restart: { try Self.restart() })
        self.cards = cards
        return cards
    }

    init(appModel: AppModel) {
        self.appModel = appModel
        engine = appModel.engine
        followHistory = BodyFollowHistory(dataRoot: appModel.engine.dataRoot, feed: appModel.engine.settingsFeed)
    }

    func rendererConnected(_ connection: UUID) async {
        BodyFacePresentation.connect(connection)
        services.connect(connection)
        await BodyFaceMotor.connect(connection, acts: engine.faceActs)
        BodyFaceDoctor.connect(connection, engine: engine)
        await followHistory.load(connection: connection)
        Task {
            do { try await BannerReplies.shared.hand() }
            catch { NativeAgentNotifications.post(title: "I couldn’t read your saved replies", body: error.localizedDescription) }
        }
    }

    func rendererDisconnected(_ connection: UUID?) async {
        UpdateController.shared.disconnect(renderer: connection)
        BodyFacePresentation.disconnect(connection)
        await SettingsDock.shared.close()
        cards = nil
        let composers = composerObservations
        composerObservations.removeAll()
        for task in composers.values { task.cancel() }
        for (id, task) in composers {
            await task.value
            await engine.providers.releaseSession(reader: id)
        }
        await palette?.close()
        await services.disconnect(connection)
    }

    func configure() async {
        returns = NotificationCenter.default.addObserver(for: MacPersonInput.PresenceChanged.self) { [weak self] message in
            if message.here { await self?.meetDay() }
        }
        await engine.pages.opens(page: "capabilities") { [weak appModel] in _ = await appModel?.refreshForSidebarItem(.capabilities) }
        await engine.pages.opens(page: "connectors") { [root = engine.dataRoot] in _ = await AgentContactHealth.shared.refresh(dataRoot: root) }
        await engine.pages.opens(page: "diagnostics") { [weak appModel] in _ = await appModel?.refreshForSidebarItem(.diagnostics) }
        BodyOAuthPlatform.call = { [engine] request in
            return try await engine.faceActs.call(request)
        }
    }

    func handle(_ act: FaceAct) async throws -> FaceActReply {
        do { return try await perform(act) }
        catch let failure as WireFailure {
            throw failure
        } catch is CancellationError { throw CancellationError() }
        catch let failure as PartCallError {
            throw WireFailure(code: failure.code, message: NativeAppSecretRedactor.redactText(failure.message), cause: nil, effects: .unknown)
        } catch {
            throw WireFailure(code: "settings_act_failed", message: "The requested operation could not complete.",
                cause: NativeAppSecretRedactor.redactText(error.localizedDescription), effects: .unknown)
        }
    }

    private func perform(_ act: FaceAct) async throws -> FaceActReply {
        switch act {
        case .observe(_, .palette):
            if palette == nil { palette = BodyFacePalette(model: try requireModel()) }
            guard let palette else { throw FaceWireError.disconnected }
            return try await palette.handle(act)
        case .observe(_, .palettePassages) where palette != nil:
            guard let palette else { throw FaceWireError.disconnected }
            return try await palette.handle(act)
        case .readConversation, .visibleReplies, .readStepThings, .readOpenWords, .takeBack, .findInTranscript,
             .readSittings, .sightView, .takeOut, .exportConversation, .observe(_, .key(.conversation)):
            return try await services.transcripts.handle(act)
        case .voice, .ingestAttachment, .releaseAttachments, .captureScreen:
            return try await services.voice.handle(act)
        case .addDeskNote, .deskCommand, .sendContactMessage, .stopContactMessage, .resendContactMessage, .exportMake,
             .readWork, .reportProtectedWindows, .reportOverlayWindows, .hud, .quitBody:
            return try await services.handle(act)
        case .reportScene(let report):
            let arrived = report.mounted && !BodyFacePresentation.isMounted
            try BodyFacePresentation.report(report)
            if arrived || report.destination?.page == "today" { Task { await meetDay() } }
            return .acknowledged
        case .followSettled(let id):
            try await followHistory.settle(through: id)
            return .acknowledged
        case .sawNews(let rows):
            try await engine.today.saw(rows)
            return .acknowledged
        case .reportInspector(let report):
            try BodyFaceDoctor.report(report)
            return .acknowledged
        case .notificationResponse(let response):
            let native = NativeAgentNotificationActions.Response(response)
            if let reply = native.typed(as: response.press) {
                try BannerReplies.shared.take(reply, from: native)
                return .acknowledged
            }
            Task { await NativeAgentNotificationActions.noteOpened(native) }
            try await handleFaceNotification(response, model: try requireModel())
            return .acknowledged
        case .letGoReply(let id):
            try BannerReplies.shared.letGo(id)
            return .acknowledged
        case .restoreConversation:
            return try await restoreFaceConversation()
        case .observe(let id, .composer(let session)):
            return try observeFaceComposer(id: id, session: session)
        case .onboarding(.greet):
            let model = try requireModel()
            return .result(.object(["routeFailure": await model.greet().map(PartFace.Value.string) ?? .null]))
        case .onboarding(.bring(let copy)):
            let model = try requireModel()
            let restart: @Sendable () async -> Void = {
                do { _ = try await model.goBack(to: copy) } catch { await SystemToastCenter.shared.push(error: error.localizedDescription) }
            }
            if case .ready = try await engine.copies.goBack(to: copy, arriving: true, whenReady: restart) { await restart() }
            return .result(.object(["ok": .bool(true)]))
        case .observe(let id, let demand):
            return try await observeFaceDemand(id: id, demand: demand)
        case .unobserve(let id):
            if let palette, palette.holds(id) { return try await palette.handle(act) }
            if services.transcripts.holds(id) { return try await services.transcripts.handle(act) }
            await engine.pages.release(reader: id)
            await engine.face.leave(id)
            if let composer = composerObservations.removeValue(forKey: id) {
                composer.cancel()
                await composer.value
                await engine.providers.releaseSession(reader: id)
            }
            return .acknowledged
        case .refresh(let scope):
            try await refresh(scope)
            return .acknowledged
        case .setPreference(let key, let value):
            return try await setFacePreference(key, value: value)
        case .openBrowser:
            BrowserWindowController.shared.showWindow()
            return .acknowledged
        case .requestUpdate(let command):
            let target = try BodyFacePresentation.current(model: requireModel())
            return try await UpdateController.shared.request(command, presentation: target)
        case .updateInteraction(let operation, let action):
            let target = try BodyFacePresentation.current(model: requireModel())
            return try UpdateController.shared.interaction(operation: operation, action: action, renderer: target.connection)
        case .beginOAuth(let provider):
            do { return try await beginFaceOAuth(provider) }
            catch is CancellationError { return .cancelled }
        case .answerCard(let answer): return try await cardActions().answer(answer)
        case .verifyCardOnReturn(let card, let session, let revision):
            return try await cardActions().verify(.init(card: card, session: session, revision: revision))
        case .runMacControl(let request):
            return try await runFaceMacControl(request)
        case .importGrokCredentials(let request):
            return try await importFaceGrokCredentials(request)
        case .reindexSpotlight:
            return try await reindexFaceSpotlight()
        case .openCard(let id):
            return try await openFaceCard(id)
        default:
            throw PartCallError(code: "act_owner_unmounted", message: "This operation belongs to an area that has not been integrated.")
        }
    }

    private func restoreFaceConversation() async throws -> FaceActReply {
        let model = try requireModel()
        guard let selected = await model.loadChatState() else {
            throw PartCallError(code: "conversation_restore_failed", message: model.statusText)
        }
        return .accepted(session: selected, turn: nil, operation: nil)
    }

    private func observeFaceComposer(id: UUID, session: String) throws -> FaceActReply {
        guard !session.isEmpty else {
            throw PartCallError(code: "conversation_required", message: "Choose a conversation before observing its composer.")
        }
        guard composerObservations[id] == nil else {
            throw PartCallError(code: "observation_exists", message: "This composer observation is already open.")
        }
        composerObservations[id] = Task { [engine] in
            async let preferences: Void = BodySettingsPreferences.reconcileComposer(engine)
            async let trust: Void = engine.trust.reconcilePolicy()
            await engine.providers.observeSession(session, reader: id)
            _ = await (preferences, trust)
        }
        return .observation(id: id)
    }

    private func observeFaceDemand(id: UUID, demand: FaceDemand) async throws -> FaceActReply {
        if case .pageAhead(let page) = demand {
            await engine.pages.observePage(page, reader: id,
                renderer: try BodyFacePresentation.current(model: requireModel()).connection, seen: false)
            return .observation(id: id)
        }
        if case .line(let page) = demand {
            await engine.pages.observe(page: page, reader: id, renderer: try BodyFacePresentation.current(model: requireModel()).connection)
            await engine.pages.look(page: page)
            return .observation(id: id)
        }
        guard case .key(let key) = demand else {
            throw PartCallError(code: "observation_owner_unmounted", message: "This presentation has not been mounted in the body.")
        }
        switch key {
        case .settings:
            try await BodySettingsPreferences.refreshPreferences(engine: engine)
        case .page(let page):
            await engine.pages.observePage(page, reader: id,
                renderer: try BodyFacePresentation.current(model: requireModel()).connection, seen: true)
            return .observation(id: id)
        case .pageTitle(let page):
            await engine.pages.observe(page: page, reader: id,
                renderer: try BodyFacePresentation.current(model: requireModel()).connection, titleOnly: true)
            try Task.checkCancellation()
            await engine.pages.look(page: page)
            return .observation(id: id)
        case .sessions, .sessionSearch:
            _ = try await engine.transcripts.readSessionIndex()
        case .sessionNavigation:
            await engine.transcripts.refreshNavigationIdentity()
            await engine.transcripts.deliverSessionFaces()
        case .turn(let session):
            await engine.face.show(turnOf: session, to: id)
        case .turns, .counts:
            try await engine.settingsFeed.deliverFaces()
        default:
            throw PartCallError(code: "observation_owner_unmounted", message: "This presentation has not been mounted in the body.")
        }
        return .observation(id: id)
    }

    private func setFacePreference(_ key: String, value: PartFace.Value) async throws -> FaceActReply {
        if key == "chatPersona" {
            guard case .string(let name) = value else {
                throw PartCallError(code: "persona_name_required", message: "I need a persona name.")
            }
            let result: String
            do { result = try await engine.personaCommand(name) }
            catch let error as PersonaEngineError {
                throw PartCallError(code: "persona_unavailable", message: error.localizedDescription)
            }
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .result(.string(result)) }
        } else if value == .null { try await engine.settingsFeed.useDeclaredPreference(key) }
        else { try await engine.settingsFeed.setPreference(value, key: key) }
        let values = try await BodySettingsPreferences.refreshPreferences(engine: engine, keys: [key])
        guard let saved = values[key] else {
            throw WireFailure(code: "preference_readback_unavailable", message: "The preference was written, but its value could not be read.",
                cause: nil, effects: .known)
        }
        return committed(saved, identities: [key])
    }

    private func beginFaceOAuth(_ provider: String) async throws -> FaceActReply {
        let result = try await NativeOAuthFlow.startOAuthFlow(platform: BodyOAuthPlatform.self, providerId: provider, dataRoot: engine.dataRoot)
        guard result.ok else {
            throw PartCallError(code: "oauth_failed", message: result.error ?? "Sign-in did not complete.")
        }
        return await settle { @MainActor in await self.publishSignIn(provider) }
    }

    private func publishSignIn(_ provider: String) async -> FaceActReply {
        var issue = await engine.providers.adoptSignIn(provider)
        let saved: PartFace.Value = .object(["credentialSaved": .bool(true)])
        do {
            let snapshot = try await refreshProviders()
            let status = snapshot.oauthStatuses[provider]
            guard status?.isSignedIn == true else {
                return .failed(WireFailure(code: "oauth_unconfirmed", message: status?.error ?? "I couldn't confirm the saved sign-in. Check Providers.",
                    cause: nil, effects: .unknown))
            }
        } catch {
            issue = WireFailure(code: "oauth_publication_failed", message: "Sign-in was saved, but Providers could not be refreshed.",
                cause: error.localizedDescription, effects: .known)
        }
        return .committed(.init(identities: [provider], value: saved, revision: nil, effects: .known, publicationFailure: issue))
    }

    private func runFaceMacControl(_ request: MacControlRequest) async throws -> FaceActReply {
        guard let action = MacControlWorkbenchAction(rawValue: request.action) else {
            throw PartCallError(code: "unknown_mac_action", message: "Choose a supported Mac control action.")
        }
        let turn = personTurn("mac_control." + request.action)
        let result = try await engine.trust.runMacControl(action: action, body: request.arguments.mapValues { JSONValue($0) },
            notificationCenterAdapter: MacNotificationPosting(turn: turn), turn: turn)
        return committed(PartFace.Value(result.toJSON(readContent: nil)))
    }

    private func importFaceGrokCredentials(_ request: GrokCredentialWrite) async throws -> FaceActReply {
        guard let secret = String(data: request.secret, encoding: .utf8) else {
            throw PartCallError(code: "invalid_secret_encoding", message: "The submitted credentials are not UTF-8.")
        }
        let root = engine.dataRoot
        let saved = try await Self.saveGrok(contact: request.contact, secret: secret, root: root)
        guard saved else {
            throw PartCallError(code: "grok_credentials_invalid", message: """
                Paste the webhook address and key: {"url":"…","key":"…"}, or the address and the key one after the other separated by a space or \
                a new line. Nothing was saved.
                """)
        }
        var issue: WireFailure?
        do { _ = try await engine.connectors.refresh().get() }
        catch { issue = WireFailure(code: "grok_publication_failed", message: "The credentials were saved, but Connectors could not be refreshed.",
            cause: error.localizedDescription, effects: .known) }
        return committed(.bool(true), identities: [request.contact, request.operation.uuidString], publicationFailure: issue)
    }

    private func reindexFaceSpotlight() async throws -> FaceActReply {
        let result = await MemorySpotlightReindexOperation.run(dataRoot: engine.dataRoot)
        await engine.memory.refreshDiagnostics()
        guard case .indexed = result else {
            throw PartCallError(code: "spotlight_reindex_failed", message: result.agentMessage)
        }
        return committed(.string(result.userMessage), identities: ["spotlight"])
    }

    private func openFaceCard(_ id: String) async throws -> FaceActReply {
        guard let place = try await engine.cardPlace(id) else {
            throw PartCallError(code: "card_conversation_unavailable",
                message: "This card has no row of its own in a conversation; it reads in the Inbox.")
        }
        try await BodyFacePresentation.current(model: requireModel()).present(.openConversation(session: place.session, message: place.row))
        do { try await ForPerson.at(engine.dataRoot).know(id, by: .opened) }
        catch { ModuleLog.app("[inbox] %@ was opened, but that could not be saved: %@", id, error.localizedDescription) }
        return .acknowledged
    }

    private func refresh(_ scope: FaceRefreshScope) async throws {
        switch scope {
        case .settings:
            _ = try await BodySettingsPreferences.refreshPreferences(engine: engine)
            _ = try await refreshProviders()
            _ = try await engine.trust.load()
            await engine.macIntegration.refresh()
        case .panel(SidebarItem.providers.rawValue):
            engine.providers.startAskingMissingModelLists()
            let saved = try await refreshProviders()
            if let issue = saved.catalogError { throw PartCallError(code: "provider_catalog_unavailable", message: issue) }
        case .panel(SidebarItem.connectors.rawValue):
            _ = try await engine.connectors.refresh().get()
            _ = try await engine.connectors.refreshWorkspaces()
        case .panel("make"):
            try await engine.make.readAgain()
            _ = await engine.desk.refreshPage()
            _ = await engine.pages.refresh(page: "desk")
        case .panel("telegram"): _ = try await engine.telegram.refresh(manager: .shared)
        case .panel(SidebarItem.personality.rawValue):
            do { try await engine.faceActs.readOnboardingFace() }
            catch is CancellationError { throw CancellationError() }
            catch { SystemToastCenter.shared.push(error: error.localizedDescription) }
            _ = try await engine.persona.loadProfile()
            _ = try await engine.persona.loadDocuments()
        case .panel(SidebarItem.cognition.rawValue):
            await engine.cognitionView.refreshObservatory(contextFlowHealthRead: { await self.engine.contextFlow.observatoryHealthState() })
        case .panel(SidebarItem.memories.rawValue):
            let issues = await engine.memory.refreshStatuses()
            await engine.memory.refreshDiagnostics()
            guard issues.isEmpty else {
                throw PartCallError(code: "memory_refresh_failed", message: issues.map { $0.error.localizedDescription }.joined(separator: "\n"))
            }
            guard let reading = await engine.pages.refresh(page: "memories") else {
                throw PartCallError(code: "memory_page_unavailable", message: "The Memories page is not registered by its body owner.")
            }
            if let error = reading.error { throw error }
        case .panel("chat.sessions"), .panel("sidebar"):
            _ = try await engine.transcripts.readSessionIndex()
            await engine.transcripts.refreshNavigationIdentity()
            await engine.transcripts.deliverSessionFaces()
        case .panel("inbox"):
            guard let reading = await engine.pages.refresh(page: "inbox") else {
                throw PartCallError(code: "inbox_page_unavailable", message: "The Inbox page is not registered by its body owner.")
            }
            if let error = reading.error { throw error }
        case .all:
            let model = try requireModel()
            await model.refreshAll()
            if let issue = model.lastRefreshError { throw PartCallError(code: "refresh_failed", message: issue) }
        case .panel(let raw):
            guard let item = SidebarItem(rawValue: raw) else {
                throw PartCallError(code: "refresh_owner_unmounted", message: "This panel has no mounted body refresh owner.")
            }
            let model = try requireModel()
            let receipt = await model.refreshForSidebarItem(item)
            try Task.checkCancellation()
            guard receipt.failedEndpoints.isEmpty else {
                throw PartCallError(code: "panel_refresh_failed",
                    message: "Couldn't refresh " + item.rawValue + ": " + receipt.failedEndpoints.joined(separator: ", ") + ".")
            }
        case .page:
            throw PartCallError(code: "refresh_owner_unmounted", message: "This refresh has no mounted settings owner.")
        }
        try await engine.settingsFeed.deliverFaces()
    }

    private func refreshProviders() async throws -> ProviderSettingsSnapshot {
        switch await engine.providers.refreshSettings(refreshCatalog: false, cause: UserFacingError.cause) {
        case .loaded(let saved): return saved
        case .failed(let detail): throw PartCallError(code: "providers_unavailable", message: detail)
        }
    }

    private func requireModel() throws -> AppModel {
        guard let appModel else { throw FaceWireError.disconnected }
        return appModel
    }

    private func personTurn(_ action: String) -> Turn {
        TurnRequest(message: "", sessionID: nil, surface: "native_actions",
            envelope: .personOnMac("mac_ui:" + action, surface: "native_actions")).turn(dataRoot: engine.dataRoot)
    }

    @concurrent private static func saveGrok(contact: String, secret: String, root: URL) async throws -> Bool {
        try GrokBotConnection.saveSecureCredentials(peer: contact, paste: secret, dataRoot: root)
    }

    private func committed(_ value: PartFace.Value, identities: [String] = [], publicationFailure: WireFailure? = nil) -> FaceActReply {
        .committed(.init(identities: identities, value: value, revision: nil, effects: .known, publicationFailure: publicationFailure))
    }

    static func restart() throws {
        var failure: Error?
        AppRelaunch.relaunchApp(terminate: AppDelegate.terminateFromRunLoop, onSpawnFailure: { failure = $0 })
        if let failure { throw failure }
    }
}
