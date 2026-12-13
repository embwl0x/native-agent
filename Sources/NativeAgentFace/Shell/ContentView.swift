import Foundation
import SwiftUI
import AppKit
import NativeAgentShared

// Blueprint: | `ContentView.swift` | `ContentView`: shell, scene navigation, first-run and window navigation |

struct ContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var appModel
    @SceneStorage("selection") private var selectionRaw = SidebarItem.chat.rawValue
    @FacePreference("nativeagent.showTour") private var showTour = false
    @FacePreference(SimpleViewMode.key) private var viewModeRaw = ""
    @FacePreference(WorkPaneSnapshot.Preferences.sidebarsHiddenKey) private var sidebarsHidden = false
    private var displayedViewMode: String {
        showTour && appModel.shellLayout?.value != nil ? SimpleViewMode.advanced : viewModeRaw
    }
    private var showsSimpleView: Bool { displayedViewMode == SimpleViewMode.simple || displayedViewMode == SimpleViewMode.hud }
    private var showsAgentView: Bool { displayedViewMode == SimpleViewMode.agent }
    @State private var didCheckFirstRunOnboarding = false
    @State private var showFirstRunOnboarding = false
    @State private var onboardingFinished = false
    @State private var firstRunReadError: String?
    @State private var showCommandPalette = false
    @State private var navigationMountID: UUID?
    @State private var shownBodyToasts: Set<UUID> = []
    @State private var chatShortcut: ChatSlashPage?
    @State private var simplePane: SimpleShellView.Pane = .agent
    @State private var agentRoom = "home"
    @State private var tourID = UUID()
    @State private var surfacePages: [ShellSurface: ShellRailRow] = [:]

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
        FacePreferences(keys: ["nativeagent.showTour", SimpleViewMode.key, WorkPaneSnapshot.Preferences.sidebarsHiddenKey], showsLoading: true) { preferenceContent }
            .onChange(of: viewModeRaw) { old, new in
                if new == SimpleViewMode.simple, !old.isEmpty, old != new { selectSidebarItem(.chat) }
            }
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

    private var preferenceContent: some View {
        let tourPresented = showTour && appModel.shellLayout?.value != nil
        let connectorPresented = showsSimpleView && isShowingChat && CardControls.shared.connectorSheet != nil
        return ZStack {
            Group {
            if let failure = appModel.settingsViewModeIssue {
                VStack(spacing: NativeAgentSpacing.lg) {
                    Text("View unavailable").font(ShellType.title)
                    Text(failure).font(ShellType.label).foregroundStyle(NativeAgentShell.secondary).textSelection(.enabled)
                    HStack {
                        Button("Choose Simple") { viewModeRaw = SimpleViewMode.simple }
                        Button("Choose Advanced") { viewModeRaw = SimpleViewMode.advanced }
                        Button("Choose Agent") { viewModeRaw = SimpleViewMode.agent }
                    }
                    .font(ShellType.label)
                    .buttonStyle(.shellPlain)
                }.padding(NativeAgentSpacing.xl)
            } else if showsSimpleView {
                SimpleShellView(pane: $simplePane, shown: shownRow, choose: { chooseSurface($0, pages: $1) }, select: { selectRow($0) })
                    .environment(\.chatPageIsVisible, !showFirstRunOnboarding)
                    .task(id: selectionRaw) { await refreshShownPage() }
            } else if showsAgentView {
                AgentScreenView(room: $agentRoom)
            } else {
            ShellFrame {
                if !sidebarsHidden {
                ShellSidebarRail(surface: shownSurface) { chooseSurface($0, pages: $1) }
                .navigationTitle("NativeAgent")
                }
            } detail: {
                ZStack {
                ChatView()
                    .environment(\.chatPageIsVisible, isShowingChat && !showFirstRunOnboarding)
                    .animation(isShowingChat ? NativeAgentMotion.crossfade : nil) {
                        $0.opacity(isShowingChat ? 1 : 0)
                    }
                    .allowsHitTesting(isShowingChat)
                    .disabled(!isShowingChat)
                    .accessibilityHidden(!isShowingChat)
                    .accessibilityElement(children: isShowingChat ? .contain : .ignore)

                ShellPlacePage(shown: shownRow) { selectRow($0) }
                }
                .task(id: selectionRaw) { await refreshShownPage() }
            }
            }
            }
            .viewModeSwitch(visible: !connectorPresented)
            .disabled(tourPresented)
            .accessibilityHidden(tourPresented || showFirstRunOnboarding)
            .onChange(of: shownRow, initial: true) {
                surfacePages[shownSurface] = shownRow
                ApplicationLifetime.shared.sceneShown()
            }

            ZStack {
                if showTour, let layout = appModel.shellLayout?.value {
                    OnboardingTourOverlay(
                        layout: layout,
                        onComplete: {
                            showTour = false
                        },
                        onSelectTab: { item in
                            selectionRaw = item.rawValue
                        }
                    )
                    .id(tourID)
                    .transition(NativeAgentMotion.fade)
                }
            }
            .animation(
                Animation.respecting(NativeAgentMotion.standard, reduceMotion: reduceMotion),
                value: showTour
            )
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
            NoticeLane(centers: [appModel.systemToasts])
                .padding(.top, NativeAgentSpacing.md)
        }
        .onChange(of: appModel.face.slot(.counts).select("toastQueues", as: CountsFace.self) {
            $0?.statuses.toastQueues.values.flatMap { $0 }
        }, initial: true) { _, toasts in
            guard let toasts else { return }
            for id in shownBodyToasts.subtracting(toasts.map(\.id)) { appModel.systemToasts.dismiss(id) }
            for toast in toasts where !shownBodyToasts.contains(toast.id) {
                appModel.systemToasts.push(SystemToast(kind: toast.kind, text: toast.text, autoDismissAfter: nil, id: toast.id, createdAt: toast.createdAt))
            }
            shownBodyToasts = Set(toasts.map(\.id))
        }
        .onAppear {
            guard navigationMountID == nil else { return }
            navigationMountID = ApplicationLifetime.shared.mountMainScene(visiblePageInput: {
                switch displayedViewMode {
                case SimpleViewMode.agent: return ["page": .string("agent_view"), "item": .string(agentRoom)]
                default:
                    if let page = ownPageID { return ["page": .string(page)] }
                    guard let page = QuietPages.shown(activeContentItem)?.id else { return nil }
                    var input: [String: PartFace.Value] = ["page": .string(page)]
                    if page == "desk", let face = appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self)?.drawnFace {
                        if let opened = face.opened, case .page("desk", let handle)? = FaceLink(opened.link), let handle {
                            input["item"] = .string(handle)
                        } else if let execution = face.sections.first(where: { $0.id == "selected-execution" })?.rows.first?.id,
                                  execution.hasPrefix("execution-detail:") {
                            input["item"] = .string("execution:" + execution.dropFirst("execution-detail:".count))
                        }
                    }
                    return input
                }
            }, landingVisible: {
                !showFirstRunOnboarding && !(showTour && appModel.shellLayout?.value != nil)
                    && appModel.settingsViewModeIssue == nil && chatShortcut == nil
            }, chatIsVisible: {
                isShowingChat && !showsAgentView && (!showsSimpleView || simplePane == .agent)
                    && !showFirstRunOnboarding && !(showTour && appModel.shellLayout?.value != nil)
                    && appModel.settingsViewModeIssue == nil && chatShortcut == nil
            }, replayTour: {
                chatShortcut = nil
                showFirstRunOnboarding = false
                tourID = UUID()
            }) { destination in
                applyNavigationDestination(destination)
            }
        }
        .onDisappear {
            guard let navigationMountID else { return }
            ApplicationLifetime.shared.unmountMainScene(id: navigationMountID)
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
                if let message = await appModel.maybeSendFirstRunGreeting(.resumeGreeting) {
                    appModel.statusText = "The first greeting did not arrive: \(message)."
                }
            }
        }
        .task(id: appModel.manualRefreshRequest) {
            guard let requested = appModel.manualRefreshRequest else { return }
            _ = await appModel.requestFaceRefresh(.all, userInitiated: true)
            if appModel.manualRefreshRequest == requested { appModel.manualRefreshRequest = nil }
        }
        .modifier(FaceObservation(demand: .key(.sessionNavigation)))
        .sheet(isPresented: $showFirstRunOnboarding) {
            OnboardingWizard {
                showFirstRunOnboarding = false
                Task {
                    selectionRaw = SidebarItem.chat.rawValue
                    await appModel.reloadPersonality()
                    _ = await appModel.refreshForSidebarItem(.chat)
                    if let message = await appModel.maybeSendFirstRunGreeting() {
                        appModel.statusText = "Onboarding finished, but \(message)."
                    }
                    onboardingFinished = true
                }
            }
            .interactiveDismissDisabled(true)
        }
        .alert("Couldn't read setup", isPresented: Binding(
            get: { firstRunReadError != nil },
            set: { if !$0 { firstRunReadError = nil } }
        )) {
            Button("Retry") {
                firstRunReadError = nil
                didCheckFirstRunOnboarding = false
                Task { await checkFirstRunOnboardingIfNeeded() }
            }
            Button("Dismiss", role: .cancel) { firstRunReadError = nil }
        } message: {
            Text(firstRunReadError ?? "")
        }
        .sheet(isPresented: $showCommandPalette) {
            CommandPaletteView(isPresented: $showCommandPalette)
        }
        .onMessage(OpenCommandPaletteRequest.self) { _ in
            guard !DeskWindowPresentation.shared.hasMountedEditor else { return }
            showCommandPalette = true
        }
        .onMessage(SkillBuildRequest.self) { message in
            selectionRaw = SidebarItem.chat.rawValue
            guard appModel.activeChatSessionId.isEmpty else { return }
            Task {
                await appModel.newChatSession()
                guard !appModel.activeChatSessionId.isEmpty else { return }
                _ = appModel.requestSkillBuild(starter: message.starter)
            }
        }
        .onMessage(OpenChatDraftRequest.self) { message in
            selectionRaw = SidebarItem.chat.rawValue
            let draft = message.draft
            guard !draft.isEmpty else { return }
            if appModel.activeChatSessionId.isEmpty { return }
            if appModel.chatDraft(for: appModel.activeChatSessionId).isEmpty {
                appModel.injectChatDraft(draft, sessionId: appModel.activeChatSessionId)
            }
        }
    }

    private func shortcutClosesItself(_ page: ChatSlashPage) -> Bool {
        if case .connector = page { return true }
        return false
    }

    private func refreshShownPage() async {
        appModel.faceRefreshIssue = nil
        await appModel.refreshPlace(activeContentItem)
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
        guard !didCheckFirstRunOnboarding else { return }
        didCheckFirstRunOnboarding = true
        guard !Task.isCancelled else { return }
        do {
            let reading = try await appModel.readOnboarding()
            guard !Task.isCancelled else { return }
            guard reading.disposition.requiresPresentation else { onboardingFinished = true; return }
        } catch {
            guard !Task.isCancelled else { return }
            firstRunReadError = error.localizedDescription
            return
        }
        selectionRaw = SidebarItem.chat.rawValue
        showTour = false
        showFirstRunOnboarding = true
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
            if case .sidebar(.chat, _) = destination { viewModeRaw = SimpleViewMode.simple }
            else { viewModeRaw = SimpleViewMode.advanced }
        }
        switch destination {
        case .chatShortcut: break
        case .ownPage(let page):
            selectionRaw = SurfaceLayout.pagePrefix + page
        case .savedThing(let saved):
            switch saved {
            case .botReply(let botID, let entryID):
                Task { await openHelperReply(botID: botID, entryID: entryID) }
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
            if target == .chat { simplePane = .agent }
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

    private func openHelperReply(botID: UUID, entryID: UUID) async {
        do {
            let request = DocumentRequest(id: UUID(), subject: .helperEntry(entryID.uuidString))
            let reply = try FaceWindowReply.value(await appModel.client.act(.requestDocument(request)))
            guard case .object(let fields) = reply,
                  case .string(let returnedBot)? = fields["bot_id"], returnedBot == botID.uuidString,
                  case .string(let session)? = fields["session_id"] else {
                throw PartCallError(code: "helper_reply_unavailable", message: "This saved reply has no matching helper conversation.")
            }
            guard await appModel.selectChatSession(id: session, userInitiated: true) else { return }
            selectSidebarItem(.chat)
        } catch { appModel.statusText = error.localizedDescription; appModel.systemToasts.push(error: appModel.statusText) }
    }

    private func chooseSurface(_ surface: ShellSurface, pages: [ShellRailRow]) {
        ApplicationLifetime.shared.personChose()
        if let page = surface.opening(pages, last: surfacePages[surface]) { selectRow(page) }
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




extension AppModel {
    func refreshPlace(_ item: SidebarItem) async {
        if item == .activity {
        } else if item == .settings || item == .ownPage
                    || (item == .memories
                        && ShellRailTabStore.shared.value(for: .memories, default: "memories") != "knowledge") {
        } else {
            await refreshForSidebarItem(item)
        }
    }
}

struct OpenCommandPaletteRequest: NotificationCenter.MainActorMessage {
    typealias Subject = NSObject
}

struct OpenActivitySectionRequest: NotificationCenter.MainActorMessage {
    typealias Subject = NSObject
    let section: ActivitySection
}

struct OpenActivityRootRequest: NotificationCenter.MainActorMessage {
    typealias Subject = NSObject
}

struct OpenChatDraftRequest: NotificationCenter.MainActorMessage {
    typealias Subject = NSObject
    let draft: String
}
