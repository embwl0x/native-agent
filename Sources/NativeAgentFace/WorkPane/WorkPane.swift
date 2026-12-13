import Foundation
import SwiftUI
import NativeAgentShared

// Blueprint: | `WorkPane.swift` | Pane state and native Make/Sense hosts; shared Steps, Screen facts and read documents; the Pane tab while the conversation holds a pane, showing the one the agent showed last; the thing the user looks at, held with the conversation whose transcript drew it and shown only in that one (on the Look tab, or in place in Simple), let go with the Look tab falling back to Steps once that conversation is no longer the open one, and never read or changed by an offscreen drawing |


enum WorkPaneTab: Hashable {
    case steps
    case screen
    case make(ref: String?)
    case sense
    case look(id: String)
    case pane

    enum Kind: String, Hashable { case steps, screen, make, sense, look, pane }

    var kind: Kind {
        switch self {
        case .steps: .steps
        case .screen: .screen
        case .make: .make
        case .sense: .sense
        case .look: .look
        case .pane: .pane
        }
    }
}

@MainActor
@Observable
final class WorkPaneState {
    static let shared = WorkPaneState()

    var tab: WorkPaneTab = .steps {
        didSet {
            if case .make(let ref) = tab { makeRef = ref }
            guard tab.kind != .look, tab.kind != .pane else { return }
            durableTab = tab.kind
            saveSelection()
        }
    }
    struct Look: Equatable {
        let session: String
        let thing: FaceResolvedAttachment
    }

    private(set) var makeRef: String?
    private(set) var look: Look?
    private(set) var looksInPlace = false
    var panes: [String: String] = [:]
    var selectedMakeVersions: [String: String] = [:] { didSet { saveSelection() } }
    private(set) var hasInvalidSavedSelection = false
    @ObservationIgnored private var canSaveSelection = false
    @ObservationIgnored private var durableTab: WorkPaneTab.Kind = .steps
    @ObservationIgnored private var closedByUser: Set<String> = []
    @ObservationIgnored private var closedWithoutTurnRoster = false
    @ObservationIgnored private var autoOpened: Set<String> = []
    @ObservationIgnored private var mountedGeometry: (id: UUID, width: Double)?

    private init() {
        defer { canSaveSelection = !hasInvalidSavedSelection }
        guard let raw = UserDefaults.standard.object(forKey: WorkPaneSnapshot.Preferences.selectionKey) else { return }
        guard let saved = raw as? [String: Any],
              let name = saved["tab"] as? String, let kind = WorkPaneTab.Kind(rawValue: name),
              kind != .look, kind != .pane, let versions = saved["versions"] as? [String: String],
              saved["reference"] == nil || saved["reference"] is String else {
            hasInvalidSavedSelection = true
            return
        }
        makeRef = saved["reference"] as? String
        selectedMakeVersions = versions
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
        var saved: [String: Any] = ["tab": durableTab.rawValue, "versions": selectedMakeVersions]
        saved["reference"] = makeRef
        UserDefaults.standard.set(saved, forKey: WorkPaneSnapshot.Preferences.selectionKey)
    }

    private(set) var isOpen: Bool {
        get { UserDefaults.standard.bool(forKey: WorkPaneSnapshot.Preferences.openKey) }
        set {
            guard isOpen != newValue else { return }
            UserDefaults.standard.set(newValue, forKey: WorkPaneSnapshot.Preferences.openKey)
        }
    }

    private var transient: Bool {
        get { UserDefaults.standard.bool(forKey: WorkPaneSnapshot.Preferences.transientKey) }
        set {
            guard transient != newValue else { return }
            UserDefaults.standard.set(newValue, forKey: WorkPaneSnapshot.Preferences.transientKey)
        }
    }

    var mountedWidth: Double? { mountedGeometry?.width }

    func setMountedWidth(_ width: Double?, for id: UUID) {
        if let width {
            mountedGeometry = (id, width)
        } else if mountedGeometry?.id == id {
            mountedGeometry = nil
        }
    }

    func snapshot(appModel: AppModel) -> WorkPaneSnapshot {
        let name: String
        let reference: String?
        switch tab {
        case .steps: name = "steps"; reference = nil
        case .screen: name = "screen"; reference = nil
        case .make(let ref):
            name = "make"
            reference = ref ?? appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self)?.newest
        case .sense: name = "sense"; reference = nil
        case .look: name = "look"; reference = looked(in: appModel.activeChatSessionId)?.title
        case .pane: name = "pane"; reference = nil
        }
        return .init(isVisible: isOpen, tab: name, reference: reference, version: reference.flatMap { selectedMakeVersions[$0] })
    }

    func closeIfIdle() {
        guard transient else { return }
        transient = false
        isOpen = false
    }

    func userToggle(appModel: AppModel) {
        if isOpen {
            if let turns = appModel.turnSessionsFace { closedByUser.formUnion(turns.activeTurnIDs.values) }
            else { closedWithoutTurnRoster = true }
            transient = false
            isOpen = false
        } else {
            userShow(tab)
        }
    }

    func userShow(_ tab: WorkPaneTab) {
        closedByUser = []
        closedWithoutTurnRoster = false
        self.tab = tab
        transient = false
        isOpen = true
    }

    func looked(in session: String) -> FaceResolvedAttachment? {
        look?.session == session ? look?.thing : nil
    }

    func userLook(_ thing: FaceResolvedAttachment, in session: String, inPlace: Bool) {
        look = Look(session: session, thing: thing)
        looksInPlace = inPlace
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
        self.tab = tab
        if !isOpen || transient { transient = tab.kind != .make && tab.kind != .pane }
        isOpen = true
    }

    func agentHide() {
        transient = false
        isOpen = false
    }

    func keep() { transient = false }

    func autoOpenMake(turnID: String) {
        guard !userClosed(turnID: turnID) else { return }
        tab = .make(ref: nil)
        transient = false
        isOpen = true
    }

    func autoOpen(turnID: String, running: some Sequence<String>) {
        guard !userClosed(turnID: turnID), !autoOpened.contains(turnID) else { return }
        autoOpened = autoOpened.intersection(running).union([turnID])
        guard !isOpen else { return }
        tab = .screen
        transient = true
        isOpen = true
    }
}


struct WorkPane: View {
    static let minimumWidth = 320.0
    static let floorWidth = 240.0

    let maximumWidth: Double
    @Environment(AppModel.self) private var appModel
    @FacePreference(WorkPaneSnapshot.Preferences.widthKey) private var storedWidth = WorkPaneSnapshot.Preferences.defaultWidth
    @State private var dragWidth: Double?
    @State private var dragStart: Double?
    @State private var mountID = UUID()
    private var sense: SenseViewFace? { appModel.face.slot(.senseView).value(as: SenseViewFace.self) }
    private var holdsPane: Bool {
        let session = appModel.activeChatSessionId
        guard let pane = WorkPaneState.shared.panes[session] else { return false }
        return appModel.face.slot(.page(PageFaceKey.pane(session, pane)))
            .select("workPane.holdsPane", as: PartFaceSnapshot.self) { $0 != nil }
    }
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.chatPageIsVisible) private var chatPageIsVisible

    var body: some View {
        FacePreferences(keys: [WorkPaneSnapshot.Preferences.widthKey]) { preferenceContent }
    }

    @ViewBuilder private var preferenceContent: some View {
        let state = WorkPaneState.shared
        let width = quietOffscreenRead ? Self.floorWidth : min(dragWidth ?? storedWidth, maximumWidth)
        let sessionId = appModel.activeChatSessionId
        let looked = quietOffscreenRead ? nil : state.looked(in: sessionId)
        HStack(spacing: 0) {
            seam(width: width)
            VStack(alignment: .leading, spacing: 0) {
                Picker("Work", selection: Binding(
                    get: { state.tab.kind },
                    set: { kind in
                        state.keep()
                        switch kind {
                        case .steps: state.tab = .steps
                        case .screen: state.tab = .screen
                        case .make: state.tab = .make(ref: state.makeRef)
                        case .sense: state.tab = .sense
                        case .look: state.tab = .look(id: looked?.id ?? "")
                        case .pane: state.tab = .pane
                        }
                    }
                )) {
                    Text("Steps").tag(WorkPaneTab.Kind.steps)
                    Text("Screen").tag(WorkPaneTab.Kind.screen)
                    Text("Make").tag(WorkPaneTab.Kind.make)
                    if sense?.html != nil || state.tab == .sense {
                        Text("Sense").tag(WorkPaneTab.Kind.sense)
                    }
                    if looked != nil {
                        Text("Look").tag(WorkPaneTab.Kind.look)
                    }
                    if holdsPane {
                        Text("Pane").tag(WorkPaneTab.Kind.pane)
                    }
                }
                .pickerStyle(.segmented)
                .font(ShellType.label)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .frame(minHeight: NativeAgentShellLayout.columnHeaderMinHeight)
                .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                .padding(.top, NativeAgentShellLayout.columnHeaderTopInset)
                .padding(.bottom, NativeAgentSpacing.xs)

                if state.hasInvalidSavedSelection {
                    Text("I couldn't read the saved Work pane selection. Tab and Make choices you pick now last until the app quits.")
                        .font(ShellType.label)
                        .foregroundStyle(NativeAgentShell.secondary)
                        .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                }

                Group {
                    switch state.tab {
                    case .steps: WorkPaneSteps(sessionId: sessionId)
                    case .screen: WorkPaneScreen(sessionId: sessionId)
                    case .make(let ref): WorkPaneMakeView(ref: ref)
                    case .sense:
                        if let sense {
                            WorkPaneSenseView(presentation: sense)
                        } else { FaceReadStatus(state: nil) }
                    case .look: WorkPaneLookView(thing: looked)
                    case .pane:
                        let page = PageFaceKey.pane(sessionId, state.panes[sessionId] ?? "")
                        ConversationPaneView(page: page, ended: { kept in
                            guard !HUDController.shared.isOn else { return }
                            state.tab = .steps
                            if let kept { ApplicationLifetime.shared.request(.ownPage(kept)) }
                        })
                        .id(page)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(minWidth: Self.floorWidth, idealWidth: width, maxWidth: width)
        .onGeometryChange(for: Double?.self) { [quietOffscreenRead, chatPageIsVisible] geometry in
            guard !quietOffscreenRead, chatPageIsVisible, geometry.size.width.isFinite, geometry.size.width > 0 else { return nil }
            return Double(geometry.size.width)
        } action: { measured in
            state.setMountedWidth(measured, for: mountID)
        }
        .onDisappear { state.setMountedWidth(nil, for: mountID) }
        .onChange(of: sessionId, initial: true) { _, now in
            if !quietOffscreenRead { state.follow(now) }
        }
        .onChange(of: storedWidth) { if dragStart == nil { dragWidth = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Work pane")
        .accessibilityIdentifier("chat.work-pane")
        .modifier(FaceObservation(demand: .key(.senseView)))
    }

    private func seam(width: Double) -> some View {
        Rectangle()
            .fill(NativeAgentShell.hairline)
            .frame(width: 1)
            .ignoresSafeArea(edges: .top)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = dragStart ?? width
                                dragStart = start
                                let lower = min(Self.minimumWidth, maximumWidth)
                                dragWidth = min(max(start - value.translation.width, lower), maximumWidth)
                            }
                            .onEnded { _ in
                                dragStart = nil
                                guard let dragWidth else { return }
                                if dragWidth == storedWidth { self.dragWidth = nil } else { storedWidth = dragWidth }
                            }
                    )
                    .accessibilityHidden(true)
            }
    }
}


struct WorkPaneSteps: View {
    let sessionId: String
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.section) {
                WorkPaneStepsLine(sessionId: sessionId)
                WorkPaneStepRows(sessionId: sessionId)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, NativeAgentShellLayout.roomGutter)
            .padding(.top, NativeAgentSpacing.xs)
            .padding(.bottom, NativeAgentShellLayout.roomGutter)
        }
        .scrollEdgeEffectStyle(quietOffscreenRead ? nil : .soft, for: .top)
    }
}

private struct WorkPaneStepsLine: View {
    private struct LineState: Equatable {
        let text: String
        let isActive: Bool
    }

    let sessionId: String
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let state = appModel.turnPart("stepsLine", for: sessionId) { turn in
            LineState(
                text: WorkPaneFace.stepsLine(turn),
                isActive: turn.map { $0.isRunning || $0.phase == .waitingOnPerson || !$0.steps.isEmpty } ?? false
            )
        }
        Text(state.text)
            .font(state.isActive ? ShellType.body : ShellType.label)
            .foregroundStyle(NativeAgentShell.secondary)
    }
}

private struct WorkPaneStepRows: View {
    let sessionId: String
    @Environment(AppModel.self) private var appModel
    @State private var session = FacePageSession()

    var body: some View {
        let steps = appModel.turnPart("steps", for: sessionId) { $0?.steps ?? [] }
        if !steps.isEmpty {
            FaceView(face: WorkPaneFace.steps(steps), door: ReadOnlyFaceDoor(), session: session)
        }
    }
}


struct WorkPaneScreen: View {
    let sessionId: String
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @State private var session = FacePageSession()

    var body: some View {
        let preview = appModel.turnPart("screenPreview", for: sessionId) { $0?.preview }
        if let preview, !preview.caption.isEmpty || preview.imageError != nil {
            ScrollView {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                    if let image = preview.imageData {
                        TurnPreviewImage(data: image, caption: preview.caption)
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous)
                                    .strokeBorder(NativeAgentShell.hairline, lineWidth: 0.5)
                            )
                            .accessibilityLabel("What I am looking at: \(preview.caption)")
                    } else if let failure = preview.imageError {
                        Text(failure).font(ShellType.caption).foregroundStyle(NativeAgentShell.secondary)
                    } else if let readText = preview.readText {
                        FaceDocumentContent(text: readText, format: "code")
                            .accessibilityLabel("What I read: \(readText)")
                    }
                    FaceView(face: WorkPaneFace.screen(preview), door: ReadOnlyFaceDoor(),
                             session: session, retaining: false)
                }
                .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                .padding(.bottom, NativeAgentShellLayout.roomGutter)
            }
            .scrollIndicators(.never)
            .scrollEdgeEffectStyle(quietOffscreenRead ? nil : .soft, for: .top)
        } else {
            NativeEmptyState(title: "Nothing on screen yet", detail: "When I drive the Mac or the browser, what I see shows here.")
        }
    }
}


struct WorkPaneHeaderButton: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatPageIsVisible) private var chatPageIsVisible
    @AppStorage(WorkPaneSnapshot.Preferences.openKey) private var isOpen = false

    private struct PillState: Equatable {
        let isWorking: Bool
        let workPill: String?
    }

    var body: some View {
        HouseGlassContainer {
            preferenceContent
        }
    }

    @ViewBuilder private var preferenceContent: some View {
        let sessionId = appModel.activeChatSessionId
        let pill = appModel.turnPart("workPill", for: sessionId) {
            PillState(isWorking: $0?.isWorking == true, workPill: $0?.workPill)
        }
        let working = !isOpen && pill.isWorking
        Button { WorkPaneState.shared.userToggle(appModel: appModel) } label: {
            HStack(spacing: 6) {
                if working {
                    PulsingDot(color: NativeAgentShell.secondary, size: 6, animates: chatPageIsVisible)
                    Text(pill.workPill ?? "Working")
                } else {
                    Text("Work")
                }
            }
            .font(ShellType.label)
            .foregroundStyle(isOpen ? NativeAgentShell.text : NativeAgentShell.secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
            .houseSurface(in: Capsule(), interactive: true, opaqueFill: NativeAgentShell.room)
        }
        .buttonStyle(.plain)
        .help(isOpen ? "Hide the Work pane (⌥⌘0)" : "Show the Work pane (⌥⌘0)")
        .accessibilityLabel(isOpen ? "Hide Work pane" : "Show Work pane")
        .accessibilityIdentifier("chat.work-button")
    }

}


struct WorkPaneAutoOpen: View {
    @Environment(AppModel.self) private var appModel
    @State private var lastMake: String?? = .none
    private var makeSignal: String?? {
        appModel.face.slot(.makeShelf).select("newest", as: MakeShelfFace.self) {
            guard let value = $0, value.state == .ready else { return nil }
            return .some(value.newest.map { ref in ref + " " + String(value.versions.filter { $0.reference == ref }.count) })
        }
    }

    var body: some View {
        let activeTurnIDs = appModel.face.slot(.turns).select("activeTurnIDs", as: TurnSessionsFace.self) {
            $0?.activeTurnIDs
        }
        let sessionId = appModel.activeChatSessionId
        let showing = appModel.turnPart("autoOpenScreen", for: sessionId) {
            $0?.preview?.isShowable == true ? $0?.activeTurnID : nil
        }
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: activeTurnIDs, initial: true) { _, active in
                if active?.isEmpty == true { WorkPaneState.shared.closeIfIdle() }
            }
            .onChange(of: showing) { _, turnID in
                guard let turnID else { return }
                WorkPaneState.shared.autoOpen(turnID: turnID, running: activeTurnIDs?.values.map { $0 } ?? [])
            }
            .modifier(FaceObservation(demand: .key(.makeShelf)))
            .onChange(of: makeSignal, initial: true) { _, signal in
                guard let newest = signal else { return }
                defer { lastMake = .some(newest) }
                guard let lastMake, newest != lastMake,
                      let turnID = appModel.turnFace(for: appModel.activeChatSessionId)?.activeTurnID
                else { return }
                WorkPaneState.shared.autoOpenMake(turnID: turnID)
            }
    }
}


struct ShellViewCommands: Commands {
    let appModel: AppModel
    private var sidebarsHidden: Bool? { appModel.facePreference(WorkPaneSnapshot.Preferences.sidebarsHiddenKey, as: Bool.self) }
    @AppStorage(WorkPaneSnapshot.Preferences.openKey) private var workPaneOpen = false
    private var viewMode: String? { appModel.facePreference(SimpleViewMode.key, as: String.self) }
    private var shotgunShortcut: String? { appModel.facePreference(ShotgunShortcut.storageKey, as: String.self) }
    private var warmth: Bool? { appModel.facePreference("uiMoodTint", as: Bool.self) }

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            if let sidebarsHidden {
                Button(sidebarsHidden ? "Show sidebar" : "Hide sidebar") {
                    appModel.setFacePreference(.bool(!sidebarsHidden), for: WorkPaneSnapshot.Preferences.sidebarsHiddenKey)
                }
                .keyboardShortcut("0", modifiers: .command)
            } else { Button("Reading the sidebar preference…") {}.disabled(true) }
            Button(workPaneOpen ? "Hide Work pane" : "Show Work pane") {
                WorkPaneState.shared.userToggle(appModel: appModel)
            }
            .keyboardShortcut("0", modifiers: [.command, .option])
            .disabled(viewMode != SimpleViewMode.advanced)
            Button(ShotgunController.shared.isShown ? "Hide Shotgun" : "Show Shotgun") {
                ShotgunController.shared.toggle()
            }
            .keyboardShortcut(shotgunShortcut.flatMap(ShotgunShortcut.init(rawValue:))?.menuModifiers
                .map { KeyboardShortcut(.space, modifiers: $0) })
            if AppearanceController.shared.isDark {
                Divider()
                if let warmth {
                    Toggle("Warmth in the glass", isOn: Binding(get: { warmth }, set: { value in
                        appModel.setFacePreference(.bool(value), for: "uiMoodTint")
                    }))
                } else { Button("Reading the warmth preference…") {}.disabled(true) }
            }
        }
    }
}
