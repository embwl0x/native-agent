import Foundation
import SwiftUI
import AppKit
import NativeAgentShared

// Blueprint: | `ContentView.swift` | `ContentView`: the place the user is at, taken from the window it takes over from (`KeptPlace`), the view it is shown in, first run and window navigation |

private struct KeptPlace: ViewModifier {
    @Binding var selection: String

    func body(content: Content) -> some View {
        content
            .onChange(of: WindowSuccession.shared.place, initial: true) { _, place in
                guard let place else { return }
                selection = place
                WindowSuccession.shared.place = nil
            }
            .onChange(of: selection) { _, place in WindowSuccession.shared.isAt(place) }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var appModel
    @SceneStorage("selection") private var selectionRaw = SidebarItem.chat.rawValue
    @FacePreference(SimpleViewMode.key) private var viewModeRaw = ""
    @FacePreference(WorkPaneSnapshot.Preferences.sidebarsHiddenKey) private var sidebarsHidden = false
    private var showsAdvancedView: Bool { viewModeRaw == SimpleViewMode.advanced }
    private var showsAgentView: Bool { viewModeRaw == SimpleViewMode.agent }
    @State private var didCheckFirstRunOnboarding = false
    @State private var setup: OnboardingWizardState?
    private var showFirstRunOnboarding: Bool { setup != nil }
    @State private var onboardingFinished = false
    @State private var palette: CommandPaletteModel?
    @State private var navigationMountID: UUID?
    @State private var chatShortcut: ChatSlashPage?
    @State private var pane: ShellPane = .agent
    @State private var agentRoom = "home"
    @State private var reach = ShellReach()

    private var ownPageID: String? {
        selectionRaw.hasPrefix(SurfaceLayout.pagePrefix) ? String(selectionRaw.dropFirst(SurfaceLayout.pagePrefix.count)) : nil
    }

    private var selection: Binding<SidebarItem> {
        Binding {
            if ownPageID != nil { return .ownPage }
            let item = SidebarItem(rawValue: selectionRaw) ?? .chat
            if let home = SidebarItem.shellHome(for: item) { return home.parent }
            return item
        } set: {
            selectSidebarItem($0)
        }
    }

    private var activeContentItem: SidebarItem {
        selection.wrappedValue
    }

    private var shownRow: ShellRailRow {
        ownPageID.map(ShellRailRow.page) ?? .item(activeContentItem)
    }

    private var shownSurface: ShellSurface { ShellSurface(activeContentItem) }

    private var isShowingChat: Bool {
        selection.wrappedValue == .chat
    }

    var body: some View {
        let windowAction = appModel.windowActions.first
        ShellRoom {
            if appModel.preferencesAreRead { window }
            else { ShellLoadingState(text: "Reading preferences…") }
        }
            .background(ShellFocusKeeper())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                    ForEach(appModel.windowActionIssues) { issue in
                        windowIssue(issue.message) { appModel.windowActionIssues.removeAll { $0.id == issue.id } }
                    }
                }
            }
            .task(id: windowAction?.id) {
                guard !Task.isCancelled, let request = windowAction else { return }
                defer { appModel.windowActions.removeAll { $0.id == request.id } }
                do { try await request.perform(appModel) }
                catch {
                    guard !Task.isCancelled, appModel.windowActions.contains(where: { $0.id == request.id }) else { return }
                    appModel.windowActionIssues.append(.init(id: request.id,
                        message: FaceActionFeedback.message(error, action: request.operation.words)))
                }
            }
            .onDisappear {
                appModel.windowActions.removeAll()
                appModel.windowActionIssues.removeAll()
            }
    }

    private var window: some View {
        let connectorPresented = viewModeRaw == SimpleViewMode.simple && isShowingChat && CardControls.shared.connectorSheet != nil
        return ShellRoom {
            Group {
            if viewModeRaw == SimpleViewMode.hud, !showFirstRunOnboarding {
                BehindHUD()
            } else if showsAgentView {
                AgentScreenView(room: $agentRoom)
            } else {
                ShellWindow(profile: showsAdvancedView ? SimpleViewMode.advanced : SimpleViewMode.simple, sidebarHidden: sidebarsHidden,
                            pane: $pane, shown: shownRow, choose: { chooseSurface($0, pages: $1) }, select: { selectRow($0) })
                    .faceStage(\.chatStage, shown: !showFirstRunOnboarding)
            }
            }
            .environment(\.shellReach, reach)
            .viewModeSwitch(visible: !connectorPresented)
            .accessibilityHidden(showFirstRunOnboarding)
            .onChange(of: shownRow, initial: true) {
                reach.last[shownSurface] = shownRow
                reach.landed(shownRow)
            }

        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if case .unavailable = appModel.shellLayout {
                SurfaceLayoutContent(appModel.shellLayout) { _ in EmptyView() }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                if let issue = appModel.faceLinkIssue {
                    windowIssue(issue) { appModel.faceLinkIssue = nil }
                }
                if let issue = appModel.faceRefreshIssue {
                    windowIssue(issue) { appModel.faceRefreshIssue = nil }
                }
            }
        }
        .disabled(chatShortcut != nil)
        .accessibilityHidden(chatShortcut != nil)
        .overlay {
            if let page = chatShortcut {
                SimpleSetupPanel(showsClose: !shortcutClosesItself(page)) { chatShortcut = nil } content: {
                    page.content { chatShortcut = nil }
                }
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                AwayLine()
                BodyNoticeLane()
            }
            .padding(.top, NativeAgentSpacing.md)
        }
        .modifier(KeptPlace(selection: $selectionRaw))
        .onAppear {
            guard navigationMountID == nil else { return }
            navigationMountID = ApplicationLifetime.shared.mountMainScene(visiblePageInput: {
                switch viewModeRaw {
                case SimpleViewMode.agent: return ["page": .string("agent_view"), "item": .string(agentRoom)]
                default:
                    if let page = ownPageID { return ["page": .string(page)] }
                    guard let page = QuietPages.shown(activeContentItem)?.id else { return nil }
                    var input: [String: PartFace.Value] = ["page": .string(page)]
                    if page == "desk", let opened = appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self)?.drawnFace?.opened,
                       case .page("desk", let handle?)? = FaceLink(opened.link) {
                        input["item"] = .string(handle)
                    }
                    return input
                }
            }, landingVisible: {
                !showFirstRunOnboarding && chatShortcut == nil
            }, chatIsVisible: {
                isShowingChat && !showsAgentView && pane == .agent
                    && !showFirstRunOnboarding && chatShortcut == nil
            }) { destination in
                applyNavigationDestination(destination)
            }
            WindowSuccession.shared.isAt(selectionRaw)
        }
        .onChange(of: appModel.activeChatSessionId) { left, _ in
            if !left.isEmpty { pane = .agent }
        }
        .onDisappear {
            guard let navigationMountID else { return }
            ApplicationLifetime.shared.unmountMainScene(id: navigationMountID)
            WindowSuccession.shared.isAt(nil)
            self.navigationMountID = nil
        }
        .onChange(of: visibleScene, initial: true) { previous, report in
            if previous?.destination != report?.destination { appModel.faceRefreshIssue = nil }
            if let report { FaceReports.shared.submit(.reportScene(report)) }
        }
        .onChange(of: ApplicationLifetime.shared.navigationReadID) { _, id in
            if id != nil { ApplicationLifetime.shared.sceneApplied() }
        }
        .task {
            await appModel.reloadPersonality()
            await checkFirstRunOnboardingIfNeeded()
        }
        .onChange(of: greetingCanProceed, initial: true) { _, ready in
            guard ready else { return }
            Task {
                if let message = await appModel.greet() {
                    appModel.systemToasts.push(error: "The first greeting did not arrive: \(message).")
                }
            }
        }
        .task(id: appModel.manualRefreshRequest) {
            guard let requested = appModel.manualRefreshRequest else { return }
            _ = await appModel.requestFaceRefresh(.all, userInitiated: true)
            if appModel.manualRefreshRequest == requested { appModel.manualRefreshRequest = nil }
        }
        .modifier(FaceObservation(demand: .key(.sessionNavigation)))
        .sheet(item: $setup) { state in
            OnboardingWizard(state: state) {
                setup = nil
                Task {
                    selectionRaw = SidebarItem.chat.rawValue
                    await appModel.reloadPersonality()
                    _ = await appModel.refreshForSidebarItem(.chat)
                    onboardingFinished = true
                }
            }
            .interactiveDismissDisabled(true)
        }
        .sheet(item: $palette) { model in
            CommandPaletteView(model: model, isPresented: Binding(get: { palette === model }, set: {
                if !$0, palette === model { palette = nil }
            }))
        }
        .onMessage(OpenCommandPaletteRequest.self) { request in
            guard !HUDController.shared.isOn else { return }
            if let palette { palette.deskOnly = request.deskOnly }
            else { palette = CommandPaletteModel(deskOnly: request.deskOnly) }
        }
        .onMessage(SkillBuildRequest.self) { message in
            showChat()
            guard appModel.activeChatSessionId.isEmpty else { return }
            appModel.startConversation()
            _ = appModel.requestSkillBuild(starter: message.starter)
        }
    }

    private func shortcutClosesItself(_ page: ChatSlashPage) -> Bool {
        if case .connector = page { return true }
        return false
    }

    private func showChat() {
        pane = .agent
        selectionRaw = SidebarItem.chat.rawValue
    }

    private func windowIssue(_ text: String, dismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top) {
            Text(text).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
            Spacer()
            Button("Dismiss", action: dismiss)
                .font(ShellType.label)
                .buttonStyle(.shellPlain)
        }.padding(NativeAgentSpacing.md)
    }

    @MainActor
    private func checkFirstRunOnboardingIfNeeded() async {
        guard !didCheckFirstRunOnboarding, !Task.isCancelled else { return }
        let state: OnboardingWizardState
        do {
            let reading = try await appModel.readOnboarding()
            guard !Task.isCancelled else { return }
            didCheckFirstRunOnboarding = true
            guard reading.disposition.requiresPresentation else { onboardingFinished = true; return }
            state = OnboardingWizardState(appModel)
            state.present(reading)
        } catch {
            guard !Task.isCancelled, !appModel.client.bodyLeft else { return }
            didCheckFirstRunOnboarding = true
            state = OnboardingWizardState(appModel)
            state.failed(error, reading: true)
        }
        selectionRaw = SidebarItem.chat.rawValue
        setup = state
    }

    private var greetingCanProceed: Bool {
        onboardingFinished && !showFirstRunOnboarding && !appModel.activeChatSessionId.isEmpty
            && appModel.providerReadiness.chatCanBegin
    }

    private var visibleScene: SceneReport? {
        guard navigationMountID != nil else { return nil }
        return ApplicationLifetime.shared.scene
    }

    private func applyNavigationDestination(_ destination: NativeAgentNavigationDestination) {
        if case .chatShortcut(let page) = destination {
            chatShortcut = page
            return
        }
        chatShortcut = nil
        if appModel.facePreference(SimpleViewMode.key, as: String.self) == SimpleViewMode.agent {
            switch destination {
            case .sidebar(.chat, _), .thread: viewModeRaw = SimpleViewMode.simple
            default: viewModeRaw = SimpleViewMode.advanced
            }
        }
        switch destination {
        case .chatShortcut: break
        case .ownPage(let page):
            selectionRaw = SurfaceLayout.pagePrefix + page
        case .thread(let thread):
            showChat()
            pane = appModel.openingRun(of: thread)
        case .savedThing(let saved):
            switch saved {
            case .dream:
                appModel.pendingPaletteDestination = saved
                selectSidebarItem(.dreams)
            case .memory:
                appModel.pendingPaletteDestination = saved
                ShellRailTabStore.shared.set("memories", for: .memories)
                selectSidebarItem(.memories)
            }
        case .activity(let section):
            applyActivitySection(section)
        case .sidebar(let target, let tab):
            if target == .chat { pane = .agent }
            if target == .activity {
                applyActivityRoot()
                return
            }
            if tab == nil, let layout = appModel.shellLayout,
               let first = ShellRailTab.all(layout).first(where: { $0.page == target })?.tabs.first?.key {
                ShellRailTabStore.shared.set(first, for: target)
            }
            selectSidebarItem(target, tab: tab)
        }
    }

    private func chooseSurface(_ surface: ShellSurface, pages: [ShellRailRow]) {
        if let page = reach.opening(surface, pages: pages) { selectRow(page) }
        else { ApplicationLifetime.shared.personChose() }
    }

    private func selectRow(_ row: ShellRailRow) {
        ApplicationLifetime.shared.personChose()
        switch row {
        case .item(let item): selectSidebarItem(item)
        case .page(let page): selectionRaw = SurfaceLayout.pagePrefix + page
        case .divider: break
        }
    }

    private func selectSidebarItem(_ target: SidebarItem, tab: String? = nil) {
        guard target != .ownPage else { return }
        let home = SidebarItem.shellHome(for: target)
        let page = home?.parent ?? target
        if let tab = tab ?? home?.tab { ShellRailTabStore.shared.set(tab, for: page) }
        selectionRaw = page.rawValue
    }

    private func applyActivitySection(_ section: ActivitySection) {
        if section == .memoryProposals {
            appModel.pendingActivitySectionRaw = nil
            ShellRailTabStore.shared.set("memories", for: .memories)
            selectionRaw = SidebarItem.memories.rawValue
            return
        }
        appModel.pendingActivitySectionRaw = section.rawValue
        selectionRaw = SidebarItem.activity.rawValue
        NotificationCenter.default.post(OpenActivitySectionRequest(section: section))
    }

    private func applyActivityRoot() {
        appModel.pendingActivitySectionRaw = nil
        selectionRaw = SidebarItem.activity.rawValue
        NotificationCenter.default.post(OpenActivityRootRequest())
    }

}


struct OpenCommandPaletteRequest: NotificationCenter.MainActorMessage {
    typealias Subject = NSObject
    var deskOnly = false
}

struct OpenActivitySectionRequest: NotificationCenter.MainActorMessage {
    typealias Subject = NSObject
    let section: ActivitySection
}

struct OpenActivityRootRequest: NotificationCenter.MainActorMessage {
    typealias Subject = NSObject
}
