import CoreGraphics
import Foundation
// Blueprint: | `FaceEnvelope.swift` | Complete typed act/call vocabulary and correlated replies on the body–face pipe, each act, call and reply handed on as one reference |

public enum FaceEnvelope: Sendable {
    public static let protocolVersion = 11
    public static let quietKey = "NATIVEAGENT_FACE_QUIET"
    case feed(FaceBatch)
    case call(id: UInt64, FaceCall)
    case reply(id: UInt64, FaceReply)
    case act(id: UInt64, FaceAct)
    case actReply(id: UInt64, FaceActReply)
}

public indirect enum FaceAct: Codable, Sendable {
    case savePageSecret(PageActRequest, secret: Data)
    case readCredential(FaceCredentialRead)
    case readProviderAccount(id: String)
    case attach(protocolVersion: Int)
    case observe(id: UUID, demand: FaceDemand)
    case pageSight(id: UUID, seen: Bool)
    case layPage(String)
    case unobserve(id: UUID)
    case refresh(FaceRefreshScope)
    case frameApplied(epoch: UUID, sequence: UInt64, barriers: [UUID])
    case cancelRequest(UInt64)
    case restoreConversation
    case createConversation(session: String)
    case selectConversation(session: String, userInitiated: Bool)
    case renameConversation(session: String, title: String)
    case archiveConversation(session: String)
    case clearConversation(session: String)
    case pinConversation(session: String)
    case unpinConversation(session: String)
    case writing(session: String, words: String?)
    case send(SendRequest)
    case followMessage(session: String, message: String, after: String?)
    case stop(session: String, expectedTurn: String?)
    case regenerate(session: String, message: String, choice: RetryChoice)
    case revise(session: String, message: String, from: String, text: String, inHand: InHand?)
    case exportConversation(ConversationExportRequest)
    case appendSlashHelp(session: String)
    case pageAct(PageActRequest)
    case requestDocument(DocumentRequest)
    case readRun(id: String)
    case setSurfaceExpanded(surface: String, block: String, open: Bool)
    case readConversation(ConversationAsk)
    case readStepThings(session: String, message: String)
    case readOpenWords(id: String)
    case takeBack(session: String, change: TranscriptChange)
    case findInTranscript(TranscriptFindAsk)
    case readSittings(session: String)
    case sightView(session: String, view: ShownView, ask: ViewAsk)
    case takeOut(session: String, address: String, title: String)
    case visibleReplies(VisibleReplyReceipt)
    case setPreference(key: String, value: PartFace.Value)
    case saveChatChoice(ChatChoiceWrite)
    case saveProviderConnection(ProviderConnectionWrite)
    case testProvider(ProviderTestRequest)
    case disconnectProvider(id: String)
    case beginOAuth(provider: String)
    case signOutProvider(id: String)
    case decideCodexCLIConsent(allow: Bool)
    case repairCodexCLIConsent
    case saveAnthropicSetupToken(secret: Data)
    case answerCard(CardAnswer)
    case verifyCardOnReturn(card: String, session: String, revision: Int)
    case saveConnectorCredentials(ConnectorCredentialWrite)
    case importGrokCredentials(GrokCredentialWrite)
    case openCard(id: String)
    case applyTrustPreset(TrustPresetRequest)
    case runMacControl(MacControlRequest)
    case setEmbeddingDownload(DownloadCommand)
    case reindexSpotlight
    case requestUpdate(UpdateCommand)
    case updateInteraction(operation: UUID, action: UpdateInteraction)
    case remember(text: String, reply: Bool?)
    case commitNote(text: String)
    case writeScratch(session: String?, key: String, value: String)
    case searchMemories(query: String)
    case forgetMemory(id: String)
    case readPersona(documents: Bool)
    case savePersonaName(String)
    case savePersonaDocument(id: String, content: String, append: Bool, expectedContent: String? = nil)
    case onboarding(OnboardingAct)
    case cognition(CognitionAct)
    case createDeskTask(title: String, objective: String)
    case deskCommand(DeskCommandRequest)
    case addDeskNote(handle: String, text: String)
    case research(query: String)
    case exportMake(MakeExportRequest)
    case readMake(reference: String, version: String)
    case findMade(ResourceGrant, made: MadeVersion?)
    case readMark(InHand, session: String)
    case readWork(UUID, saidIn: String?)
    case senseViewEvent(presentation: String, revision: String, event: PartFace.Value)
    case sendContactMessage(ContactSendRequest)
    case stopContactMessage(contact: String, record: String)
    case resendContactMessage(contact: String, item: String, session: String)
    case ingestAttachment(AttachmentTransfer)
    case releaseAttachments([String])
    case captureScreen
    case openBrowser
    case voice(VoiceAct)
    case handBackMacControl(expectedGeneration: UInt64)
    case reportScene(SceneReport)
    case followSettled(id: UUID)
    case sawNews(rows: [PartFace.Row])
    case reportProtectedWindows(ProtectedWindowsReport)
    case reportOverlayWindows(numbers: [Int])
    case reportInspector(RendererInspectorReport)
    case notificationResponse(NotificationResponse)
    case letGoReply(UUID)
    case hud(up: Bool)
    case quitBody
}

public enum RetryChoice: String, Codable, Sendable { case continueFromResults, restartConfirmed }
public enum DownloadCommand: String, Codable, Sendable { case pause, resume }
public enum UpdateCommand: String, Codable, Sendable {
    case check, showAvailableUpdate
}

public enum OnboardingAct: Codable, Sendable {
    case start
    case greet
    case complete(agentName: String, personaType: String, userName: String)
    case resume
    case repairProfile(agentName: String, personaType: String, userName: String)
    case reset(confirmed: Bool)
    case bring(copy: String)
    case leaveCopy
}

public enum CognitionAct: Codable, Sendable {
    case runMicrocycle
    case runReflection
    case clearTransientState
    case settleContinuity
    case resetContinuity
    case setAblation(name: String, enabled: Bool)
}

public enum VoiceAct: Codable, Sendable {
    case beginDictation(id: UUID, session: String)
    case finishDictation(id: UUID)
    case discardDictation(id: UUID)
    case speak(id: UUID, session: String?, message: String?, text: String)
    case stopSpeech(id: UUID)
    case editUnsent(id: UUID, text: String)
    case sendUnsent(id: UUID, text: String)
    case discardUnsent(id: UUID)
}

public indirect enum FaceActReply: Codable, Sendable {
    case acknowledged
    case messageTurn(String?, end: TurnPresentationPhase?, answer: String? = nil, issue: String? = nil)
    case accepted(session: String, turn: String?, operation: UUID?)
    case committed(CommittedResult)
    case result(PartFace.Value)
    case pageRead(PartFace)
    case documentPresentation(FaceDocumentPresentation)
    case pageOutcome(FaceActOutcome)
    case artifact(ArtifactGrant)
    case attachments([FaceResolvedAttachment])
    case conversation(ConversationAnswer)
    case transcriptFind(TranscriptFindAnswer)
    case sittings([TalkSitting])
    case view(ViewDrawing?)
    case make(MakePreviewFace)
    case found(MadeVersion?)
    case makeExportChoice(MakeExportChoice)
    case provider(ProviderSettingsFace)
    case providerTest(ProviderTestReply)
    case trust(TrustSettingsFace)
    case persona(PersonaSettingsFace)
    case onboarding(disposition: OnboardingDisposition, detail: String?)
    case card(CardActionResult)
    case observation(id: UUID)
    case voice(VoiceFace)
    case named(NamedThingFace?)
    case cancelled
    case refused(WireFailure)
    case failed(WireFailure)
}

public indirect enum FaceCall: Codable, Sendable {
    case showMainWindow(destination: FaceDestination?)
    case summon
    case handOver(HandOver)
    case showWaiting
    case replyToBanner(BannerReply)
    case navigate(FaceNavigationRequest)
    case readScene
    case openConversation(session: String, message: String?)
    case readDetachedConversations
    case readComposer(session: String)
    case readComposerControls(turn: String?)
    case editComposer(ComposerEditRequest)
    case clearAcceptedComposer(ComposerAcceptedEdit)
    case openComposerCard(name: String)
    case closeComposerCard
    case showCardControl(identity: CardIdentity, presentation: CardControlPresentation)
    case closeCardControl(CardIdentity)
    case showWorkPane(tab: String, reference: String?, made: MadeAsk?, turn: String)
    case hideWorkPane
    case readWorkPane
    case desk(DeskPresentationRequest)
    case prepareChatDraft(text: String)
    case showProviderSetup(provider: String, operation: UUID)
    case showGrokSetup(contact: String, operation: UUID)
    case closeGrokSetup(contact: String)
    case showMacControlWorkbench
    case chooseSharedFolder(operation: UUID)
    case chooseSenseDestination(operation: UUID, suggestedName: String)
    case chooseActivityExclusion(operation: UUID)
    case runOAuthSession(OAuthPresentationRequest)
    case showPermissionGuidance(capability: String, bodyBundleURL: String, window: CGRect?)
    case placePermissionGuidance(window: CGRect?)
    case renderPage(PageRenderRequest)
    case drawPane(PaneDrawRequest)
    case framePane(PaneRoom.Ask)
    case readPaneViews(page: String)
    case setHUD(chat: HUDChat?, locked: Bool?)
    case stepAside(driver: DriverIdentity?)
    case toggleShotgun
    case agentHandsMoved(driver: DriverIdentity?)
    case agentPointerMoved(PointerPresentation)
    case agentMarked(MarkPresentation?)
    case passPointerThrough(operation: UUID, x: Double, y: Double, driver: DriverIdentity?)
    case restorePointerInteraction(operation: UUID)
    case checkKeyboard
    case readInspectorHealth
    case rearmInspectorSubscription(view: UUID, subscription: UUID?)
    case presentUpdate(UpdatePresentationRequest)
    case openBundledReference(name: String)
    case copyText(String)
    case leaving(BodyLeaving)
    case cancelCall(UInt64)
}

public enum BodyLeaving: String, Codable, Sendable { case quit, replaced }

public enum DeskPresentationRequest: Codable, Sendable {
    case findItem, newTask, research
    case note(handle: String)
    case copy(text: String)
    case select(handle: String?)
}

public indirect enum FaceReply: Codable, Sendable {
    case acknowledged
    case navigation(NavigationReceipt)
    case scene(SceneReport)
    case composer(ComposerSnapshot)
    case composerControls(ComposerControlsSnapshot)
    case composerEdit(ComposerEditResult)
    case detachedSessions([String])
    case workPane(WorkPaneSnapshot)
    case folder(ChosenFolder?)
    case destination(ResourceGrant?)
    case exclusion(ChosenExclusion?)
    case oauthCallback(url: String)
    case cancelled
    case rendered(PageRenderResult)
    case paneDrawn(PaneDrawing)
    case paneRoom(PaneRoom)
    case summoned(HUDChat?)
    case paneViews([PaneViewSight])
    case hudState(chat: HUDChat, locked: Bool, changed: Bool, room: PaneRoom)
    case effect(FaceEffectReceipt)
    case inspector(RendererInspectorReport)
    case refused(WireFailure)
    case failed(WireFailure)
}

public struct CardActionResult: Codable, Sendable {
    public var identity: CardIdentity
    public var controlIdentity: CardIdentity?
    public var verified: Bool
    public var effects: FaceEffects
    public var failure: WireFailure?
    public init(identity: CardIdentity, effects: FaceEffects, failure: WireFailure?,
                controlIdentity: CardIdentity? = nil, verified: Bool = false) {
        self.identity = identity; self.effects = effects
        self.controlIdentity = controlIdentity; self.verified = verified
        self.failure = failure
    }
}
