import AppKit
import Foundation
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `ApplicationLifetime.swift` | Scene mounting and navigation: a page asked for is gone to (in the HUD, on the chat, page or kept pane), quietly or brought forward, with a receipt read from what mounted. The morning offer alone stays on the HUD card |

enum NativeAgentNavigationDestination: Equatable, Sendable {
    case sidebar(SidebarItem, tab: String? = nil)
    case ownPage(String)
    case thread(ShellPane)
    case activity(ActivitySection)
    case chatShortcut(ChatSlashPage)
    case savedThing(PaletteSavedDestination)
}

struct WayBack: Equatable {
    let page: String
    let title: String
    let destination: FaceDestination
}

enum NativeAgentNavigationRequestReceipt { case deliveredToMountedScene, queuedForMainScene }

@MainActor @Observable
final class ApplicationLifetime {
    static let shared = ApplicationLifetime()
    static let mainSceneID = "main"
    var appModel: AppModel?
    @ObservationIgnored private var openMainWindow: (() -> Void)?
    @ObservationIgnored private var windowOwed = false
    @ObservationIgnored private var pending: [NativeAgentNavigationDestination] = []
    @ObservationIgnored private var mounted: (id: UUID, input: () -> [String: PartFace.Value]?, landingVisible: () -> Bool, chatIsVisible: () -> Bool,
        deliver: (NativeAgentNavigationDestination) -> Void)?
    private(set) var navigationReadID: UUID?
    @ObservationIgnored private var navigationRead: (id: UUID, scene: UUID, destination: FaceDestination, detailParent: String?, hud: HUDPane?,
        reports: AsyncStream<(SceneReport?, String?)>.Continuation)?
    private var mountedDetail: (parent: String, destination: FaceDestination)?

    var visiblePageInput: [String: PartFace.Value]? { mounted?.input() }
    var chatIsVisible: Bool? { mounted?.chatIsVisible() }

    func personChose() {
        finishNavigationRead(observe: false, reason: "The user chose another destination before the read finished.")
    }
    var visiblePageID: String? {
        guard case .string(let page)? = visiblePageInput?["page"] else { return nil }
        return page
    }
    var currentPage: QuietPage? { visiblePageID.flatMap { QuietPages.page(named: $0) } }

    func configureMainWindowOpening(_ open: @escaping @MainActor () -> Void) {
        let mounting = openMainWindow == nil
        openMainWindow = open
        guard windowOwed || (mounting && (!pending.isEmpty || appModel?.windowActions.isEmpty == false)) else { return }
        windowOwed = false
        Task { @MainActor in open() }
    }
    func mountMainScene(visiblePageInput: @escaping () -> [String: PartFace.Value]? = { nil },
                        landingVisible: @escaping () -> Bool, chatIsVisible: @escaping () -> Bool,
                        deliver: @escaping (NativeAgentNavigationDestination) -> Void) -> UUID {
        let id = UUID()
        finishNavigationRead(observe: false, reason: "The main scene was replaced before the read finished.")
        mountedDetail = nil
        mounted = (id, visiblePageInput, landingVisible, chatIsVisible, deliver)
        if HUDController.shared.isOn, let main = ShotgunController.mainWindow() { HUDController.shared.mainWindowArrived(main) }
        drain()
        DetachedChatWindowController.shared.restoreFromPersist()
        FaceReports.shared.sceneChanged()
        return id
    }
    func unmountMainScene(id: UUID) {
        if mounted?.id == id {
            mounted = nil
            mountedDetail = nil
            finishNavigationRead(observe: false, reason: "The main scene closed before the read finished.")
            if let connection = FaceReports.shared.connectionID {
                FaceReports.shared.submit(.reportScene(.init(connection: connection, id: id, destination: nil,
                    composerSession: nil, selectedSession: nil, mounted: false)))
            }
        }
    }
    @discardableResult func request(_ destination: NativeAgentNavigationDestination) -> NativeAgentNavigationRequestReceipt {
        let openedInHUD = HUDController.shared.isOn && HUDController.shared.open(destination)
        pending.append(destination)
        if !openedInHUD { activateMainWindow() }
        guard mounted != nil else { return .queuedForMainScene }
        drain()
        return .deliveredToMountedScene
    }
    func activateMainWindow() {
        if HUDController.shared.isOn {
            if mounted == nil { openMainWindow?() }
            return
        }
        NSApp.activate()
        openMainWindow?()
    }
    var mainInView: Bool {
        !HUDController.shared.isOn && Self.inView(ShotgunController.mainWindow())
    }

    static func inView(_ window: NSWindow?) -> Bool {
        guard let window, window.isVisible, !window.isMiniaturized, window.alphaValue > 0 else { return false }
        return window.attachedSheet == nil && window.occlusionState.contains(.visible)
    }

    private func drain() {
        guard let mounted else { return }
        let destinations = pending
        pending.removeAll()
        for destination in destinations { mounted.deliver(destination) }
        FaceReports.shared.sceneChanged()
    }
    var scene: SceneReport? {
        guard let mounted, let connection = FaceReports.shared.connectionID else { return nil }
        let input = mounted.input()
        let destination: FaceDestination?
        if case .string(let page)? = input?["page"] {
            if let mountedDetail, mountedDetail.parent == page {
                destination = mountedDetail.destination
            } else {
                let item: String?
                if case .string(let value)? = input?["item"] { item = value } else { item = nil }
                destination = .init(page: page, item: item, session: nil, message: nil)
            }
        } else { destination = nil }
        return .init(connection: connection, id: mounted.id, destination: destination,
                     composerSession: QuietSelfAdmin.shared.composerCards == nil ? nil : appModel?.activeChatSessionId,
                     selectedSession: appModel?.activeChatSessionId, mounted: true)
    }
    func sceneReport() throws -> SceneReport {
        guard let scene else { throw PartCallError(code: "scene_unmounted", message: "The main scene is not mounted.") }
        return scene
    }

    func sceneApplied() {
        guard let read = navigationRead, let mounted, mounted.id == read.scene else { return }
        if !mounted.landingVisible() {
            finishNavigationRead(observe: false, reason: "An overlay obscured the mounted destination.")
            return
        }
        if read.detailParent != nil, visiblePageID != read.destination.page || read.destination.item != nil { return }
        finishNavigationRead()
    }

    func detailApplied(parent: String, page: String, item: String?, readID: UUID?, failure: String? = nil) {
        guard visiblePageID == parent || visiblePageID == page else { return }
        if failure == nil {
            mountedDetail = (parent, .init(page: page, item: item, session: nil, message: nil))
        } else if mountedDetail?.destination.page == page, mountedDetail?.destination.item == item {
            mountedDetail = nil
        }
        guard let read = navigationRead, read.detailParent == parent, read.destination.page == page, let readID, readID == navigationReadID,
              appModel?.pendingPageItem == nil, appModel?.pendingMemoryFaceTarget == nil else { return }
        if failure == nil, read.destination.item != nil, item == nil { return }
        finishNavigationRead(observe: mounted?.landingVisible() == true, reason: failure)
    }

    func detailRemoved(page: String, item: String?) {
        if mountedDetail?.destination.page == page, mountedDetail?.destination.item == item { mountedDetail = nil }
        guard let read = navigationRead, read.detailParent != nil, read.destination.page == page, read.destination.item == item else { return }
        finishNavigationRead(observe: false, reason: "The destination closed before its read finished.")
    }

    func detailDismissed(parent: String, readID: UUID?) {
        guard visiblePageID == parent, navigationRead?.detailParent == parent, let readID, readID == navigationReadID else { return }
        finishNavigationRead(observe: false, reason: "The destination closed before its read finished.")
    }

    private func finishNavigationRead(observe: Bool = true, reason: String? = nil) {
        guard let read = navigationRead else { return }
        if observe, var report = try? sceneReport(), report.id == read.scene {
            if read.destination.item == "board", report.destination?.page == "desk", report.destination?.item == nil,
               let face = appModel?.face.slot(.page("desk")).value(as: PartFaceSnapshot.self)?.drawnFace,
               !face.sections.contains(where: { $0.id == "selected-execution" || $0.id == "selected-unavailable" }) {
                report.destination?.item = "board"
            }
            if let layout = appModel?.shellLayout, let page = report.destination?.page, page != "desk",
               report.destination?.item == nil, let item = read.destination.item, let sidebar = QuietPages.page(named: page)?.navigationItem,
               let tabs = ShellRailTab.all(layout).first(where: { $0.page == sidebar })?.tabs,
               tabs.contains(where: { $0.key == item }), let first = tabs.first?.key {
                report.destination?.item = ShellRailTabStore.shared.value(for: sidebar, default: first)
            }
            if let appModel, let page = report.destination?.page, page == read.destination.page, report.destination?.item == nil,
               let item = read.destination.item, page != "desk", Self.holds(item, on: page, appModel: appModel) { report.destination?.item = item }
            let visible = read.hud.map { HUDController.shared.inView($0) }
                ?? (mainInView && (read.destination.page != "chat" || chatIsVisible == true))
            read.reports.yield((report, reason ?? (visible ? nil : "I couldn't confirm the page was in view on the Mac.")))
        } else if let reason {
            read.reports.yield((nil, reason))
        }
        read.reports.finish()
        navigationRead = nil
        navigationReadID = nil
    }
    private static func landingPage(_ page: QuietPage, item: String?, appModel: AppModel) -> String {
        guard page.navigationItem == .memories, let item, !item.isEmpty else { return page.id }
        if let memory = MemoriesFaceTarget(row: item) { return memory == .graph ? "knowledge" : page.id }
        let parent = SidebarItem.shellHome(for: .memories)?.parent ?? .memories
        guard let tab = SidebarItem.shellHome(for: .knowledge)?.tab,
              item.caseInsensitiveCompare(tab) == .orderedSame || ShellRailTab.match(item, page: parent, layout: appModel.shellLayout) == tab
        else { return page.id }
        return "knowledge"
    }

    private static func holds(_ item: String, on page: String, appModel: AppModel) -> Bool {
        guard let snapshot = appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self) else { return true }
        guard let face = snapshot.drawnFace else { return false }
        return face.sections.contains { $0.id == item } || face.allRows.contains { $0.id == item || $0.running == true }
    }

    func navigate(_ request: FaceNavigationRequest, byPerson: Bool = false) async throws -> FaceReply {
        let target = request.destination
        var shown = target
        guard let appModel else { throw FaceWireError.disconnected }
        if request.policy == .morning, HUDController.shared.isOn {
            guard HUDController.shared.panels[.presence]?.isVisible == true else {
                return .navigation(.init(disposition: .unavailable, destination: shown, reason: "The HUD card is not up."))
            }
            HUDController.shared.morningOffered = true
            return .acknowledged
        }
        if request.policy == .morning {
            let session = appModel.activeChatSessionId
            guard mounted?.landingVisible() == true, !appModel.holdsUnsentWork(session), !appModel.hands.holds(session) else {
                return .navigation(.init(disposition: .unavailable, destination: shown, reason: "I left your work in view."))
            }
        }
        if let asked = target.session {
            if byPerson { appModel.openConversation(asked) } else {
                let choice = appModel.choosePlace()
                let chosen = try appModel.acceptedConversation(await appModel.checkedFaceAct(.selectConversation(session: asked, userInitiated: false)))
                guard appModel.placeChoice == choice else {
                    throw PartCallError(code: "navigation_overtaken", message: "The window was taken before this move landed.")
                }
                appModel.arrive(at: chosen)
            }
            let session = appModel.activeChatSessionId
            shown.session = session
            appModel.pendingChatReveal = target.message.map { TranscriptReveal(session: session, message: $0, passage: target.passage) }
        }
        let destination: NativeAgentNavigationDestination
        var diagnosticsRun: String?
        var pendingPageItem: FaceDestination?
        var detailParent: String?
        var row: String?
        if target.session != nil { destination = .sidebar(.chat) }
        else if target.page == "approvals" { destination = .activity(.approvals) }
        else if target.page == "today_inbox" { destination = .activity(.inbox) }
        else if target.page == "memory_proposals" { destination = .activity(.memoryProposals) }
        else if let page = QuietPages.navigationPage(named: target.page, appModel: appModel) {
            let targetItem = page.navigationItem
            shown = .init(page: Self.landingPage(page, item: target.item, appModel: appModel), item: target.item, session: nil, message: nil)
            let home = SidebarItem.shellHome(for: targetItem)
            let item = home?.parent ?? targetItem
            var tab = home?.tab
            if targetItem == .knowledge {
                detailParent = home.flatMap { SidebarItem.doorPage($0.parent) }
                if detailParent == "memories", target.item?.isEmpty ?? true {
                    appModel.pendingMemoryFaceTarget = .init(page: "memories", item: MemoriesFaceTarget.graph.row, session: nil, message: nil)
                }
            }
            if let handle = target.item, !handle.isEmpty {
                if targetItem == .desk {
                    try Task.checkCancellation()
                    let selected = try await appModel.client.act(.deskCommand(.init(command: "select", handle: handle, arguments: [:]))).checkedCommit()
                    if case .string(let canonical) = selected.value { shown.item = canonical }
                    else if handle == "board" { shown.item = "board" }
                }
                else if targetItem == .memories, let memory = MemoriesFaceTarget(row: handle) {
                    appModel.pendingMemoryFaceTarget = .init(page: "memories", item: memory.row, session: nil, message: nil)
                    tab = "memories"
                    if memory == .graph { shown.item = nil }
                    detailParent = "memories"
                } else if targetItem == .knowledge {
                    try Task.checkCancellation()
                    guard case .string(let graphItem) = try await appModel.client.act(
                        .requestDocument(.init(id: UUID(), subject: .pageItem(page: "knowledge", item: handle)))).checkedValue() else {
                        throw FaceActionFeedback.unexpected("the knowledge item")
                    }
                    pendingPageItem = .init(page: "knowledge", item: graphItem, session: nil, message: nil)
                    shown.item = graphItem == "upkeep" ? graphItem : "entity:" + graphItem
                } else if targetItem == .memories, shown.page == "knowledge", let graphTab = SidebarItem.shellHome(for: .knowledge)?.tab {
                    shown.item = nil
                    tab = graphTab
                    detailParent = "memories"
                } else {
                    if let match = ShellRailTab.match(handle, page: item, layout: appModel.shellLayout) {
                        tab = match
                        shown.item = match
                    } else {
                        if targetItem == .diagnostics {
                            _ = try await appModel.client.act(.readRun(id: handle)).checkedValue()
                            diagnosticsRun = handle
                            tab = "diagnostics"
                            detailParent = "diagnostics"
                        } else if targetItem == .memories {
                            shown.item = MemoriesFaceTarget.memory(handle).row
                            appModel.pendingMemoryFaceTarget = shown
                            tab = "memories"
                            detailParent = "memories"
                        } else if Self.holds(handle, on: page.id, appModel: appModel) {
                            row = handle
                        } else {
                            throw PartCallError(code: "page_item_unavailable", message: "This page has no current item named " + handle + ".")
                        }
                    }
                }
            }
            destination = targetItem == .ownPage ? .ownPage(page.id) : .sidebar(targetItem, tab: tab)
        } else {
            throw PartCallError(code: "page_unavailable", message: "The requested page is absent from my current face.")
        }
        try Task.checkCancellation()
        if let row {
            if byPerson, let from = currentPage, from.id != shown.page {
                appModel.wayBack = WayBack(page: shown.page, title: from.title, destination: .init(page: from.id, item: nil,
                    session: from.id == "chat" ? appModel.activeChatSessionId : nil, message: nil))
            }
            appModel.pageSessions.page(shown.page).seek(row: row)
        }
        if request.policy != .foreground {
            finishNavigationRead(observe: false, reason: "A later navigation overtook the destination read.")
            guard let mounted else {
                return .navigation(.init(disposition: .unavailable, destination: shown, reason: "The main scene is not mounted."))
            }
            let pane = HUDController.shared.go(to: destination)
            mounted.deliver(destination)
            appModel.pendingPageItem = pendingPageItem
            if let diagnosticsRun { appModel.diagnosticsRunID = diagnosticsRun }
            FaceReports.shared.sceneChanged()
            if request.observeLanding == true {
                let id = UUID()
                let (reports, publisher) = AsyncStream<(SceneReport?, String?)>.makeStream()
                navigationRead = (id, mounted.id, shown, detailParent, pane, publisher)
                defer { if navigationRead?.id == id { finishNavigationRead(observe: false) } }
                if let pane, let panel = HUDController.shared.panels[pane] { await HUDMotion.arrival(panel)?.park() }
                try Task.checkCancellation()
                if navigationRead?.id == id { navigationReadID = id }
                var reader = reports.makeAsyncIterator()
                let (landed, failure) = await reader.next() ?? (nil, nil)
                return .navigation(.init(disposition: .mounted, destination: shown,
                    reason: failure ?? (landed == nil ? "The mounted destination did not finish its read during this call." : nil), landed: landed))
            }
            return .navigation(.init(disposition: .mounted, destination: shown, reason: nil))
        }
        appModel.pendingPageItem = pendingPageItem
        let receipt = self.request(destination)
        if let diagnosticsRun { appModel.diagnosticsRunID = diagnosticsRun }
        return .navigation(.init(disposition: receipt == .deliveredToMountedScene ? .mounted : .queued,
                                 destination: shown, reason: nil))
    }
    func showWindow(destination: FaceDestination?) async throws -> FaceReply {
        if HUDController.shared.isOn {
            activateMainWindow()
            if let destination { return try await navigate(.init(destination: destination, policy: .foreground), byPerson: true) }
            HUDController.shared.showChat()
            return .acknowledged
        }
        if let openMainWindow { openMainWindow() } else { windowOwed = true }
        NSApp.activate()
        if let destination { return try await navigate(.init(destination: destination, policy: .foreground), byPerson: true) }
        return .acknowledged
    }
}
