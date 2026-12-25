import AppKit
import Foundation
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `WorkPaneState.swift` | What the Work pane shows and whose it is: its tab, open or closed, the turns the user closed it in and the turns their hand was on it, kept between launches but for a page, a thing looked at and a pane; each piece's picked version with whether the user or the agent picked it; the Make tab opening the wall, and a piece made in a turn opening the pane on that piece, or springing in on the wall and leaving an open piece alone when Make already stands; the panes out of each conversation; the thing the user looks at, held with the conversation whose transcript drew it and shown only in that one (on the Look tab, or in place in Simple), let go with the Look tab falling back to Steps once that conversation is no longer the open one, and never read or changed by an offscreen drawing |

enum WorkPaneTab: Hashable {
    case steps
    case screen
    case make(ref: String?)
    case sense
    case look(id: String)
    case pane
    case page(BesidePlace)

    enum Kind: String, Hashable { case steps, screen, make, sense, look, pane, page

        var lasts: Bool {
            switch self {
            case .steps, .screen, .make, .sense: true
            case .look, .pane, .page: false
            }
        }
    }

    var kind: Kind {
        switch self {
        case .steps: .steps
        case .screen: .screen
        case .make: .make
        case .sense: .sense
        case .look: .look
        case .pane: .pane
        case .page: .page
        }
    }
}

@MainActor
@Observable
final class WorkPaneState {
    static let shared = WorkPaneState()

    var tab: WorkPaneTab = .steps {
        didSet {
            endPreviewChoice()
            behind = nil
            if case .make(let ref) = tab { makeRef = ref }
            madeMoved()
            guard tab.kind.lasts else { return }
            durableTab = tab.kind
            saveSelection()
        }
    }
    struct Look: Equatable {
        let session: String
        let thing: FaceResolvedAttachment
        let row: [FaceResolvedAttachment]
    }

    private var makeRef: String?
    var askedOnDesk: String?
    private(set) var look: Look?
    private(set) var looksInPlace = false
    enum Mark: Hashable, Codable {
        case piece(String, InHand.Rendition?)
        case attachment(String, String, String, InHand.Rendition?)
    }

    var spots: [Mark: InHand.Spot] = [:]
    var madeOrigin: InHand?
    private(set) var panes: [String: [String]] = [:]
    var selectedMakeVersions: [String: String] = [:] {
        didSet {
            agentPicks = agentPicks.filter { selectedMakeVersions[$0.key] == $0.value }
            saveSelection()
            madeMoved()
        }
    }
    @ObservationIgnored var agentPicks: [String: String] = [:] { didSet { if agentPicks != oldValue { saveSelection() } } }
    @ObservationIgnored var made: [Bool: MadeSeen] = [:]
    @ObservationIgnored var madeWait: ScopedWaiter?
    private(set) var hasInvalidSavedSelection = false
    @ObservationIgnored private var canSaveSelection = false
    @ObservationIgnored private var durableTab: WorkPaneTab.Kind = .steps
    @ObservationIgnored private var closedByUser: Set<String> = []
    @ObservationIgnored private var closedWithoutTurnRoster = false
    @ObservationIgnored private var autoOpened: Set<String> = []
    @ObservationIgnored var handled: Set<String> = []
    @ObservationIgnored var held: Held?
    @ObservationIgnored var behind: WorkPaneTab?
    var attention: BesideAttention?
    private struct PreviewChoice {
        let session: String
        let turn: String
        let occurrence: PresentationOccurrence
        var mount: UUID?
    }
    @ObservationIgnored private var previewChoice: PreviewChoice?
    @ObservationIgnored private var mountedGeometry: (id: UUID, width: Double)?

    func hold(_ pane: String, in session: String) {
        panes[session] = (panes[session] ?? []).filter { $0 != pane } + [pane]
    }

    func meet(_ pane: String, in session: String) {
        if panes[session]?.contains(pane) != true { hold(pane, in: session) }
    }

    func drop(_ pane: String, in session: String) {
        if session.isEmpty { panes = [:] } else if pane.isEmpty { panes[session] = nil } else { panes[session]?.removeAll { $0 == pane } }
    }

    func here(in session: String, appModel: AppModel) -> [String] {
        (panes[session] ?? []).filter { pane in
            appModel.face.slot(.page(PageFaceKey.pane(session, pane)))
                .select("workPane.holdsPane", as: PartFaceSnapshot.self) { $0?.host == .work }
        }
    }

    private init() {
        defer { canSaveSelection = !hasInvalidSavedSelection }
        guard let raw = UserDefaults.standard.object(forKey: WorkPaneSnapshot.Preferences.selectionKey) else { return }
        guard let saved = raw as? [String: Any],
              let name = saved["tab"] as? String, let kind = WorkPaneTab.Kind(rawValue: name),
              kind.lasts, let versions = saved["versions"] as? [String: String],
              saved["reference"] == nil || saved["reference"] is String else {
            hasInvalidSavedSelection = true
            return
        }
        makeRef = saved["reference"] as? String
        selectedMakeVersions = versions
        agentPicks = saved["agentPicks"] as? [String: String] ?? [:]
        tab = switch kind {
        case .screen: .screen
        case .make: .make(ref: makeRef)
        case .sense: .sense
        default: .steps
        }
        durableTab = tab.kind
    }

    private func saveSelection() {
        guard canSaveSelection else { return }
        var saved: [String: Any] = ["tab": durableTab.rawValue, "versions": selectedMakeVersions, "agentPicks": agentPicks]
        saved["reference"] = makeRef
        UserDefaults.standard.set(saved, forKey: WorkPaneSnapshot.Preferences.selectionKey)
    }

    var isOpen = UserDefaults.standard.bool(forKey: WorkPaneSnapshot.Preferences.openKey) {
        didSet {
            guard isOpen != oldValue else { return }
            UserDefaults.standard.set(isOpen, forKey: WorkPaneSnapshot.Preferences.openKey)
            madeMoved()
        }
    }

    var transient: Bool {
        get { UserDefaults.standard.bool(forKey: WorkPaneSnapshot.Preferences.transientKey) }
        set {
            guard transient != newValue else { return }
            UserDefaults.standard.set(newValue, forKey: WorkPaneSnapshot.Preferences.transientKey)
        }
    }

    var mountedWidth: Double? { mountedGeometry?.width }

    func endPreviewChoice() { previewChoice = nil }

    static func visibleChat(_ appModel: AppModel) -> Bool {
        guard ApplicationLifetime.shared.mainInView, ApplicationLifetime.shared.chatIsVisible == true else { return false }
        return appModel.facePreference(SimpleViewMode.key, as: String.self) == SimpleViewMode.advanced
    }

    private func live(_ choice: PreviewChoice, _ appModel: AppModel) -> Bool {
        guard choice.session == appModel.activeChatSessionId, Self.visibleChat(appModel),
              let turn = appModel.turnFace(for: choice.session), turn.activeTurnID == choice.turn,
              turn.turnID == choice.turn, turn.isRunning, turn.preview?.isShowable == true else { return false }
        return choice.occurrence.current(appModel)
    }

    func setMountedWidth(_ width: Double?, for id: UUID, appModel: AppModel) {
        if let width {
            mountedGeometry = (id, width)
            guard let choice = previewChoice else { return }
            guard isOpen, choice.mount == nil || choice.mount == id, live(choice, appModel),
                  choice.occurrence.withheld ? tab != .screen : tab == .screen else { return endPreviewChoice() }
            previewChoice?.mount = id
        } else if mountedGeometry?.id == id {
            mountedGeometry = nil
            if previewChoice?.mount == id { endPreviewChoice() }
        }
    }

    func snapshot(appModel: AppModel) -> WorkPaneSnapshot {
        let reference: String? = switch tab {
        case .make(let ref): ref
        case .look: looked(in: appModel.activeChatSessionId)?.title
        case .page(let place): place.link
        case .steps, .screen, .sense, .pane: nil
        }
        return .init(isVisible: isOpen, tab: tab.kind.rawValue, reference: reference, version: reference.flatMap { selectedMakeVersions[$0] })
    }

    func closeIfIdle() {
        endPreviewChoice()
        putBack()
        handled = []
        guard transient else { return }
        transient = false
        isOpen = false
    }

    func userToggle(appModel: AppModel, byPerson: Bool) {
        let choice = previewChoice
        endPreviewChoice()
        if isOpen {
            if byPerson, let choice, !choice.occurrence.withheld, let mount = choice.mount,
               mount == mountedGeometry?.id, tab == .screen, live(choice, appModel) {
                choice.occurrence.displaced(byPerson: byPerson, appModel: appModel)
            }
            if let turns = appModel.turnSessionsFace { closedByUser.formUnion(turns.activeTurnIDs.values) }
            else { closedWithoutTurnRoster = true }
            if let turn = appModel.turnFace(for: appModel.activeChatSessionId)?.activeTurnID { closedByUser.insert(turn) }
            let before = held?.tab
            take()
            behind = before
            isOpen = false
        } else {
            userShow(behind ?? tab)
            if byPerson, let choice, choice.occurrence.withheld, isOpen, live(choice, appModel) {
                if tab == .screen { choice.occurrence.displaced(byPerson: byPerson, appModel: appModel) }
                else { previewChoice = choice }
            }
        }
    }

    func selectScreen(appModel: AppModel, mount: UUID, byPerson: Bool) {
        let choice = previewChoice
        tab = .screen
        guard let choice, choice.occurrence.withheld, isOpen, choice.mount == mount,
              mountedGeometry?.id == mount, live(choice, appModel) else { return }
        choice.occurrence.displaced(byPerson: byPerson, appModel: appModel)
    }

    func userShow(_ tab: WorkPaneTab) {
        closedByUser = []
        closedWithoutTurnRoster = false
        take()
        self.tab = tab
        isOpen = true
    }

    func looked(in session: String) -> FaceResolvedAttachment? {
        look?.session == session ? look?.thing : nil
    }

    func userLook(_ thing: FaceResolvedAttachment, among row: [FaceResolvedAttachment], in session: String, inPlace: Bool) {
        look = Look(session: session, thing: thing, row: row)
        looksInPlace = inPlace
    }

    func userStepLook(_ by: Int) {
        guard let look, let place = look.row.firstIndex(where: { $0.id == look.thing.id }), look.row.indices.contains(place + by) else { return }
        self.look = Look(session: look.session, thing: look.row[place + by], row: look.row)
        if tab.kind == .look { tab = .look(id: look.row[place + by].id) }
    }

    func endLookInPlace() { looksInPlace = false }

    func follow(_ session: String) {
        guard let look, look.session != session else { return }
        self.look = nil
        looksInPlace = false
        if tab.kind == .look { tab = .steps }
    }

    func userClosed(turnID: String) -> Bool {
        closedWithoutTurnRoster || closedByUser.contains(turnID)
    }

    func agentShow(_ tab: WorkPaneTab) {
        settle()
        self.tab = tab
        if !isOpen || transient { transient = tab.kind != .make && tab.kind != .pane }
        isOpen = true
    }

    func agentHide() {
        endPreviewChoice()
        behind = held?.tab
        settle()
        transient = false
        isOpen = false
    }

    func autoOpenMake(_ reference: String, turnID: String) {
        guard !userClosed(turnID: turnID) else { return }
        held = nil
        handled.insert(turnID)
        if !isOpen || tab.kind != .make {
            if selectedMakeVersions[reference] != nil, HUDController.shared.work != .make(ref: reference) {
                selectedMakeVersions[reference] = nil
            }
            tab = .make(ref: reference)
        }
        transient = false
        isOpen = true
    }

    func autoOpen(session: String, turnID: String, appModel: AppModel) {
        guard !userClosed(turnID: turnID), !autoOpened.contains(turnID),
              session == appModel.activeChatSessionId, Self.visibleChat(appModel) else { return }
        if let running = appModel.turnSessionsFace?.activeTurnIDs { autoOpened.formIntersection(running.values) }
        autoOpened.insert(turnID)
        guard !isOpen || held?.isOpen == false, let occurrence = PresentationOccurrence(.screen, appModel: appModel) else { return }
        let choice = PreviewChoice(session: session, turn: turnID, occurrence: occurrence)
        guard live(choice, appModel) else { return }
        if !occurrence.withheld {
            held = nil
            tab = .screen
            transient = true
            isOpen = true
        }
        previewChoice = choice
    }
}
