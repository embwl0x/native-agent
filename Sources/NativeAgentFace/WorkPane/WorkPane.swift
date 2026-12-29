import AppKit
import Combine
import Foundation
import SwiftUI
import NativeAgentShared

// Blueprint: | `WorkPane.swift` | The Work pane beside the talk: its tabs and native Make/Sense hosts, shared Steps, Screen facts and read documents, the page the agent works on under that page's own name, the Pane tab while a pane of the conversation is out to the Work pane, showing the one the user last took out, the others reached from its title, and one closed let go; its width moved by its divider or VoiceOver; any press in it said to its state as the user's hand; the button that opens it, and the piece or live preview that does |

struct WorkPane: View {
    static let minimumWidth = 320.0
    static let floorWidth = 240.0
    static let inset = EdgeInsets(top: NativeAgentSpacing.xs, leading: NativeAgentShellLayout.roomGutter,
                                  bottom: NativeAgentShellLayout.roomGutter, trailing: NativeAgentShellLayout.roomGutter)

    let maximumWidth: Double
    @Environment(AppModel.self) private var appModel
    @FacePreference(WorkPaneSnapshot.Preferences.widthKey) private var storedWidth = WorkPaneSnapshot.Preferences.defaultWidth
    @State private var dragWidth: Double?
    @State private var dragStart: Double?
    @State private var mountID = UUID()
    private var sense: SenseViewFace? { appModel.face.slot(.senseView).value(as: SenseViewFace.self) }
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.chatStage) private var chatStage
    private var chatPageIsVisible: Bool { chatStage.shown }

    var body: some View {
        let state = WorkPaneState.shared
        let width = quietOffscreenRead ? Self.floorWidth : min(dragWidth ?? storedWidth, maximumWidth)
        let sessionId = appModel.activeChatSessionId
        let looked = quietOffscreenRead ? nil : state.looked(in: sessionId)
        let held = state.here(in: sessionId, appModel: appModel)
        let heldPage = held.last.map { PageFaceKey.pane(sessionId, $0) }
        HStack(spacing: 0) {
            seam(width: width)
            VStack(alignment: .leading, spacing: 0) {
                ShellTabs(tabs: tabs(looked: looked != nil, hasPane: heldPage != nil, place: state.place(in: sessionId)), selection: Binding(
                    get: { state.tab.kind },
                    set: { kind in
                        guard !quietOffscreenRead else { return }
                        let byPerson = NativePersonInput.currentActivation
                        state.take()
                        switch kind {
                        case .steps: state.tab = .steps
                        case .screen: state.selectScreen(appModel: appModel, mount: mountID, byPerson: byPerson)
                        case .make: state.tab = .make(ref: nil)
                        case .sense: state.tab = .sense
                        case .look: state.tab = .look(id: looked?.id ?? "")
                        case .pane: state.tab = .pane
                        case .page: if let place = state.place(in: sessionId) { state.tab = .page(place) }
                        }
                    }
                ), label: "Work")
                .controlSize(.small)
                .frame(minHeight: NativeAgentShellLayout.columnHeaderMinHeight)
                .padding(.horizontal, Self.inset.leading)
                .padding(.top, NativeAgentShellLayout.columnHeaderTopInset)
                .padding(.bottom, NativeAgentSpacing.xs)

                FacePreferenceIssue(key: WorkPaneSnapshot.Preferences.widthKey)
                    .padding(.horizontal, Self.inset.leading)

                if state.hasInvalidSavedSelection {
                    Text("I couldn't read the saved Work pane selection. Tab and Make choices you pick now last until the app quits.")
                        .font(ShellType.label)
                        .foregroundStyle(ShellInk.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Self.inset.leading)
                        .padding(.bottom, NativeAgentSpacing.xs)
                }

                Group {
                    switch state.tab {
                    case .steps: WorkPaneSteps(sessionId: sessionId)
                    case .screen: WorkPaneScreen(sessionId: sessionId)
                    case .make(let ref): WorkPaneMakeView(ref: ref).modifier(MadeSightHeard(hud: false))
                    case .sense:
                        if let sense {
                            WorkPaneSenseView(presentation: sense)
                        } else { FaceReadStatus(state: nil) }
                    case .look: WorkPaneLookView(thing: looked)
                    case .pane:
                        if let heldPage {
                            VStack(alignment: .leading, spacing: 0) {
                                WorkPaneOthers(session: sessionId, held: held)
                                ConversationPaneView(page: heldPage, host: .work).id(heldPage)
                            }
                        } else { WorkPaneSteps(sessionId: sessionId) }
                    case .page(let place): BesidePage(place: place).id(place)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .simultaneousGesture(TapGesture().onEnded { if !quietOffscreenRead { state.take() } })
            }
        }
        .frame(minWidth: Self.floorWidth, idealWidth: width, maxWidth: width)
        .onGeometryChange(for: Double?.self) { [quietOffscreenRead, chatPageIsVisible] geometry in
            guard !quietOffscreenRead, chatPageIsVisible, geometry.size.width.isFinite, geometry.size.width > 0 else { return nil }
            return Double(geometry.size.width)
        } action: { measured in
            state.setMountedWidth(measured, for: mountID, appModel: appModel)
        }
        .onDisappear { state.setMountedWidth(nil, for: mountID, appModel: appModel) }
        .onChange(of: sessionId, initial: true) { _, now in
            if !quietOffscreenRead { state.follow(now) }
        }
        .onChange(of: heldPage) { was, now in
            guard !quietOffscreenRead, state.tab.kind == .pane else { return }
            if now == nil { state.tab = .steps }
            guard let was, let gone = PageFaceKey.paneParts(was), gone.session == sessionId, !HUDController.shared.isOn,
                  let kept = PaneLook.kept(gone.id, of: was, appModel: appModel) else { return }
            ApplicationLifetime.shared.request(.ownPage(kept))
        }
        .onChange(of: storedWidth) { if dragStart == nil { dragWidth = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Work pane")
        .accessibilityIdentifier("chat.work-pane")
        .modifier(FaceObservation(demand: .key(.senseView)))
    }

    private func tabs(looked: Bool, hasPane: Bool, place: BesidePlace?) -> [ShellTab<WorkPaneTab.Kind>] {
        let state = WorkPaneState.shared
        var tabs: [ShellTab<WorkPaneTab.Kind>] = [
            ShellTab(key: .steps, title: "Steps"),
            ShellTab(key: .screen, title: "Screen"),
            ShellTab(key: .make, title: "Make"),
        ]
        if sense?.html != nil || state.tab == .sense { tabs.append(ShellTab(key: .sense, title: "Sense")) }
        if looked { tabs.append(ShellTab(key: .look, title: "Look")) }
        if hasPane { tabs.append(ShellTab(key: .pane, title: "Pane")) }
        if let place { tabs.append(ShellTab(key: .page, title: place.title)) }
        return tabs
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
                    .accessibilityElement()
                    .accessibilityLabel("Work pane width")
                    .accessibilityValue("\(Int(width)) points")
                    .accessibilityAdjustableAction { direction in
                        let step = direction == .increment ? 40.0 : -40.0
                        storedWidth = min(max(width + step, min(Self.minimumWidth, maximumWidth)), maximumWidth)
                    }
            }
    }
}

private struct WorkPaneOthers: View {
    let session: String
    let held: [String]
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let state = WorkPaneState.shared
        if held.count > 1, let shown = held.last {
            Menu {
                ForEach(held.dropLast().reversed(), id: \.self) { pane in
                    Button(title(pane)) { state.hold(pane, in: session) }
                }
            } label: {
                Text(title(shown)).font(ShellType.labelSemibold).foregroundStyle(ShellInk.quiet).lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Show another of this conversation's panes")
            .padding(.horizontal, WorkPane.inset.leading)
            .padding(.bottom, NativeAgentSpacing.xs)
        }
    }

    private func title(_ pane: String) -> String {
        appModel.face.slot(.page(PageFaceKey.pane(session, pane))).select("workPane.title", as: PartFaceSnapshot.self) { $0?.face?.title } ?? pane
    }
}


struct WorkPaneSteps: View {
    private enum Shown: Equatable { case reading, idle(String), working }

    let sessionId: String
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead

    var body: some View {
        let shown = appModel.turnPart("stepsShown", for: sessionId) { turn -> Shown in
            guard let turn else { return .reading }
            let active = turn.isRunning || turn.phase == .waitingOnPerson || !turn.steps.isEmpty
            return active ? .working : .idle(WorkPaneFace.stepsLine(turn))
        }
        switch shown {
        case .reading:
            ShellLoadingState(text: WorkPaneFace.stepsLine(nil))
                .padding(WorkPane.inset)
        case .idle(let line):
            NativeEmptyState(title: "No steps yet", detail: line, inset: WorkPane.inset.leading)
        case .working:
            ScrollView {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.lg) {
                    WorkPaneStepsLine(sessionId: sessionId)
                    WorkPaneStepRows(sessionId: sessionId)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(WorkPane.inset)
            }
            .scrollEdgeEffectStyle(quietOffscreenRead ? nil : .soft, for: .top)
        }
    }
}

private struct WorkPaneStepsLine: View {
    private struct LineState: Equatable {
        let text: String
        let isRunning: Bool
    }

    let sessionId: String
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let state = appModel.turnPart("stepsLine", for: sessionId) { turn in
            LineState(text: WorkPaneFace.stepsLine(turn), isRunning: turn?.isRunning == true)
        }
        Text(state.text)
            .font(ShellType.body)
            .foregroundStyle(state.isRunning ? ShellInk.text : ShellInk.quiet)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct WorkPaneStepRows: View {
    @State private var activityTarget: WorkDetailTarget?
    let sessionId: String
    @Environment(AppModel.self) private var appModel
    @State private var session = FacePageSession()

    var body: some View {
        let steps = appModel.turnPart("steps", for: sessionId) { $0?.steps ?? [] }
        if !steps.isEmpty {
            FaceView(face: WorkPaneFace.steps(steps), door: ReadOnlyFaceDoor { MacFaceLinks.open($0, appModel, card: $activityTarget) }, session: session)
                .workDetail($activityTarget)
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
                        Text(failure).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    } else if let readText = preview.readText {
                        FaceDocumentContent(text: readText, format: "code")
                            .accessibilityLabel("What I read: \(readText)")
                    }
                    FaceView(face: WorkPaneFace.screen(preview), door: ReadOnlyFaceDoor(),
                             session: session, retaining: false)
                }
                .padding(WorkPane.inset)
            }
            .scrollIndicators(.never)
            .scrollEdgeEffectStyle(quietOffscreenRead ? nil : .soft, for: .top)
        } else {
            NativeEmptyState(title: "Nothing on screen yet", detail: "When I drive the Mac or the browser, what I see shows here.", inset: WorkPane.inset.leading)
        }
    }
}


struct WorkPaneHeaderButton: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    private var chatPageIsVisible: Bool { chatStage.shown }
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
        Button { WorkPaneState.shared.userToggle(appModel: appModel, byPerson: NativePersonInput.currentActivation) } label: {
            HStack(spacing: NativeAgentSpacing.xs) {
                if working {
                    PulsingDot(color: NativeAgentShell.secondary, size: 6, animates: chatPageIsVisible)
                    Text(pill.workPill ?? "Working")
                } else {
                    Text("Work")
                }
            }
            .font(ShellType.label)
            .foregroundStyle(isOpen ? ShellInk.text : ShellInk.quiet)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, NativeAgentSpacing.md)
            .frame(minHeight: NativeAgentShellLayout.controlHeight)
            .houseSurface(in: Capsule(), interactive: true, opaqueFill: NativeAgentShell.room)
            .animation(NativeAgentMotion.spring, value: working)
        }
        .buttonStyle(.plain)
        .help(isOpen ? "Hide the Work pane (⌥⌘0)" : "Show the Work pane (⌥⌘0)")
        .accessibilityLabel(isOpen ? "Hide Work pane" : "Show Work pane")
        .accessibilityIdentifier("chat.work-button")
    }

}


struct WorkPaneAutoOpen: View {
    @Environment(\.chatStage) private var chatStage
    private var chatPageIsVisible: Bool { chatStage.shown }
    @Environment(AppModel.self) private var appModel
    private struct MakeSignal: Equatable {
        let reference: String?
        let version: String?
    }
    @State private var lastMake: MakeSignal?
    private var makeSignal: MakeSignal? {
        appModel.face.slot(.makeShelf).select("newest", as: MakeShelfFace.self) {
            guard let shelf = $0, shelf.state == .ready else { return nil }
            let version = shelf.newest.flatMap { ref in shelf.versions.last { $0.reference == ref }?.version }
            return MakeSignal(reference: shelf.newest, version: version)
        }
    }

    var body: some View {
        let activeTurnIDs = appModel.face.slot(.turns).select("activeTurnIDs", as: TurnSessionsFace.self) {
            $0?.activeTurnIDs
        }
        let sessionId = appModel.activeChatSessionId
        let showing = appModel.turnPart("autoOpenScreen", for: sessionId) {
            $0?.preview?.isShowable == true && $0?.isRunning == true && $0?.turnID == $0?.activeTurnID ? $0?.activeTurnID : nil
        }
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: activeTurnIDs, initial: true) { _, active in
                if active?.isEmpty == true { WorkPaneState.shared.closeIfIdle() }
            }
            .onChange(of: showing) { _, turnID in
                let work = WorkPaneState.shared
                work.endPreviewChoice()
                guard chatPageIsVisible, let turnID else { return }
                work.autoOpen(session: sessionId, turnID: turnID, appModel: appModel)
            }
            .onChange(of: chatPageIsVisible) { _, visible in
                if !visible { WorkPaneState.shared.endPreviewChoice() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { notice in
                guard let window = notice.object as? NSWindow, window === ShotgunController.mainWindow(),
                      !window.occlusionState.contains(.visible) else { return }
                WorkPaneState.shared.endPreviewChoice()
            }
            .onDisappear { WorkPaneState.shared.endPreviewChoice() }
            .modifier(FaceObservation(demand: .key(.makeShelf)))
            .onChange(of: makeSignal, initial: true) { _, signal in
                guard let newest = signal else { return }
                defer { lastMake = newest }
                guard let lastMake, newest != lastMake, let reference = newest.reference, newest.version != nil,
                      let turnID = appModel.turnFace(for: appModel.activeChatSessionId)?.activeTurnID
                else { return }
                WorkPaneState.shared.autoOpenMake(reference, turnID: turnID)
            }
    }
}


struct ShellViewCommands: Commands {
    let appModel: AppModel
    private var sidebarsHidden: Bool { appModel.facePreference(WorkPaneSnapshot.Preferences.sidebarsHiddenKey, as: Bool.self) ?? false }
    @AppStorage(WorkPaneSnapshot.Preferences.openKey) private var workPaneOpen = false
    private var viewMode: String? { appModel.facePreference(SimpleViewMode.key, as: String.self) }
    private var shotgunShortcut: String? { appModel.facePreference(ShotgunShortcut.storageKey, as: String.self) }
    private var warmth: Bool { appModel.facePreference("uiMoodTint", as: Bool.self) ?? true }

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button(sidebarsHidden ? "Show sidebar" : "Hide sidebar") {
                appModel.setFacePreference(.bool(!sidebarsHidden), for: WorkPaneSnapshot.Preferences.sidebarsHiddenKey)
            }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(![SimpleViewMode.simple, SimpleViewMode.advanced].contains(viewMode))
            unsaved(WorkPaneSnapshot.Preferences.sidebarsHiddenKey)
            Button(workPaneOpen ? "Hide Work pane" : "Show Work pane") {
                WorkPaneState.shared.userToggle(appModel: appModel, byPerson: NativePersonInput.currentActivation)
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
                Toggle("Warmth in the glass", isOn: Binding(get: { warmth }, set: { value in
                    appModel.setFacePreference(.bool(value), for: "uiMoodTint")
                }))
                unsaved("uiMoodTint")
            }
        }
    }

    @ViewBuilder private func unsaved(_ key: String) -> some View {
        if let issue = appModel.preferenceIssue(key) {
            Text(issue)
            if appModel.lookEdits[key]?.issue != nil {
                Button("Try saving it again") { appModel.retryPreference(key) }
                Button("Put it back") { appModel.putBackPreference(key) }
            }
        }
    }
}
