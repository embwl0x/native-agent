import Foundation
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `AppModel.swift` | Renderer selections, shared edit drafts, what each page's ask bar last sent and which helpers' composers write to the agent instead, each live pane's one session (`PaneSessions`), what the user holds in each conversation (`hands`), a retired pane let go by the sessions, the Work pane and the HUD at once, what this window last held (`picture`), and the pipe client's finished face values |

@MainActor @Observable
final class AppModel {
    let client: PipeFaceClient
    var face: FaceFeed { client.face }
    let systemToasts = SystemToastCenter()
    @ObservationIgnored private var signIns: [String: OAuthSignInFlow] = [:]

    func signInFlow(for provider: OAuthProvider) -> OAuthSignInFlow {
        if let flow = signIns[provider.id] { return flow }
        let flow = OAuthSignInFlow(provider: provider)
        signIns[provider.id] = flow
        return flow
    }

    var statusText = "Connecting…"
    var faceLinkIssue: String?
    var faceRefreshIssue: String?
    var manualRefreshRequest: UUID?
    @ObservationIgnored var chatRefreshes: [FaceRefreshScope: (reading: Task<FaceActReply, any Error>, queued: Task<FaceActReply, any Error>?)] = [:]
    var windowActions: [FaceWindowAction] = []
    var windowActionIssues: [FaceWindowAction.Issue] = []
    var activeChatSessionId = ""
    var chatPlaces: [String: ChatPlace] = [:]
    @ObservationIgnored var placeChoice = UUID()
    var chatTitleEdits: [String: HeldEdit<String>] = [:]
    var chatPinEdits: [String: HeldEdit<Bool>] = [:]
    var lookEdits: [String: HeldEdit<PartFace.Value>] = [:]
    @ObservationIgnored var preferenceSaves: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var chatComposerDrafts: [String: ChatComposerDraft] = [:]
    var chatPendingAttachments: [String: [FaceAttachment]] = [:]
    var chatCapturing: [UUID: ComposerSubmission] = [:]
    @ObservationIgnored var chatSendTails: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    var chatSent: [String: [SentMessage]] = [:]
    @ObservationIgnored var chatSentAfter: [String: Set<String>?] = [:]
    var chatChoices: [ChatChoiceChange] = []
    @ObservationIgnored var chatChoiceTail: Task<(session: String, words: String), Error>?
    var chatSpoken: [String: Date] = [:]
    @ObservationIgnored var chatAccepted: [String: Date] = [:]
    @ObservationIgnored var chatAsked: [String: (session: String, isTaken: Bool)] = [:]
    @ObservationIgnored var chatLastCounted: [String: Date] = [:]
    var chatAttachmentFailures: [String: String] = [:]
    var pendingChatReveal: TranscriptReveal?
    @ObservationIgnored var threadPlaces: [String: SimpleThreadPlace] = [:]
    var tableFocus: (id: UUID, elements: [String]?, version: String)?
    var pendingMemoryFaceTarget: FaceDestination?
    var waitingAsked: UUID?
    var pendingPaletteDestination: PaletteSavedDestination?
    var pendingPageItem: FaceDestination?
    var wayBack: WayBack?
    var pendingActivitySectionRaw: String?
    var diagnosticsRunID: String?
    private let editDrafts = FaceEditDrafts()
    @ObservationIgnored var messageFollowers: [String: Task<Void, Never>] = [:]
    var askDrafts: [String: PartFace.Opened] = [:]
    var askBar: [String: AskBarSent] = [:] {
        didSet {
            for (id, task) in messageFollowers where !askBar.values.contains(where: { $0.message == id }) { task.cancel() }
        }
    }
    @ObservationIgnored private(set) lazy var rowNotes = FaceRowNotes { [weak self] row in self?.answerNote(row) }
    var askedAboutHelpers: Set<String> = []
    let pageSessions = FacePageSessions()
    let hands = ConversationHands()
    let writing: WritingNotes
    let picture = HeldPicture()
    let tableLooks = TableLooks()
    let paneSessions = PaneSessions()
    let inspectorStore = TurnInspectorStore()

    init(client: PipeFaceClient) {
        self.client = client
        writing = WritingNotes(client: client)
        pageSessions.defaultNotice = { [weak self] words in self?.systemToasts.push(success: words) }
        client.face.removed = { [weak self] key in
            guard case .page(let page) = key else { return }
            self?.paneSessions.end(page)
            if let pane = PageFaceKey.paneParts(page) {
                WorkPaneState.shared.drop(pane.id, in: pane.session)
                HUDController.shared.retired(page)
            }
            FaceSourcePages.end(page)
        }
        FaceSourcePages.open(client.face)
        client.onReceiptFailure = { [weak self] failure in
            self?.setFailureStatus(failure, action: "confirm this window's update")
            self?.faceLinkIssue = failure.localizedDescription
        }
        showChosenTurn()
        hearSessionCounts()
        hearWaitingList()
        sayArrivals()
    }

    var agentDisplayName: String { settingsPersonaDisplayName }
    var agentAddressName: String { agentDisplayName }

    func setFailureStatus(_ error: any Error, action: String) {
        statusText = FaceActionFeedback.message(error, action: action)
    }

    func greet() async -> String? {
        do {
            let value = try await client.act(.onboarding(.greet)).checkedValue()
            guard case .object(let fields) = value else { throw FaceActionFeedback.unexpected("the greeting disposition") }
            switch fields["routeFailure"] {
            case .string(let issue): return issue
            case .null?: return nil
            default: throw FaceActionFeedback.unexpected("the greeting route outcome")
            }
        } catch { return error.localizedDescription }
    }

    func editDraft<Value>(_ subject: String, seed: @autoclosure () -> Value) -> Value {
        editDrafts.value(subject, seed: seed())
    }
    func setEditDraft<Value>(_ value: Value, for subject: String) {
        editDrafts.set(value, for: subject)
    }
    func clearEditDraft(_ subject: String) { editDrafts.clear(subject) }
}
