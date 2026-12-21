import AppKit
import Foundation
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `ApplicationLifetime.swift` | Scene mounting and navigation, window following and learned moves between pages |

enum NativeAgentNavigationDestination: Equatable, Sendable {
    case sidebar(SidebarItem, tab: String? = nil)
    case ownPage(String)
    case activity(ActivitySection)
    case chatShortcut(ChatSlashPage)
    case savedThing(PaletteSavedDestination)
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
        replayTour: () -> Void, deliver: (NativeAgentNavigationDestination) -> Void)?
    @ObservationIgnored private var agentShown: [String: PartFace.Value]?
    @ObservationIgnored private var agentLanding: String?
    @ObservationIgnored private(set) var personMoves = 0
    private(set) var navigationReadID: UUID?
    @ObservationIgnored private var navigationRead: (scene: UUID, destination: FaceDestination, detailParent: String?,
        reports: AsyncStream<(SceneReport?, String?)>.Continuation)?
    private var mountedDetail: (parent: String, destination: FaceDestination)?

    var visiblePageInput: [String: PartFace.Value]? { mounted?.input() }
    var chatIsVisible: Bool? { mounted?.chatIsVisible() }

    func sceneShown() {
        if visiblePageInput == agentShown || (agentLanding != nil && visiblePageID == agentLanding) {
            agentShown = nil; agentLanding = nil
        } else {
            personMoves += 1
            FaceFollows.shared.endChoice()
            if visiblePageID != "chat" { FaceFollows.shared.clearChatStepsHold() }
        }
    }
    func personChose(page: String? = nil, byPerson: Bool = false) {
        FaceFollows.shared.chose(page, byPerson: byPerson)
        personMoves += 1
        FaceFollows.shared.clearChatStepsHold()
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
                        replayTour: @escaping () -> Void,
                        deliver: @escaping (NativeAgentNavigationDestination) -> Void) -> UUID {
        FaceFollows.shared.endChoice()
        let id = UUID()
        finishNavigationRead(observe: false, reason: "The main scene was replaced before the read finished.")
        mountedDetail = nil
        mounted = (id, visiblePageInput, landingVisible, chatIsVisible, replayTour, deliver)
        if HUDController.shared.isOn, let main = ShotgunController.mainWindow() { HUDController.shared.mainWindowArrived(main) }
        drain()
        FaceReports.shared.sceneChanged()
        return id
    }
    func unmountMainScene(id: UUID) {
        if mounted?.id == id {
            FaceFollows.shared.endChoice()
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
        FaceFollows.shared.endChoice()
        if HUDController.shared.isOn, HUDController.shared.open(destination) {
            pending.append(destination)
            guard mounted != nil else { return .queuedForMainScene }
            drain()
            return .deliveredToMountedScene
        }
        pending.append(destination)
        activateMainWindow()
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
    func deliverQuietly(_ destination: NativeAgentNavigationDestination) -> Bool {
        if HUDController.shared.isOn { HUDController.shared.follow(destination) }
        guard let mounted else { return false }
        mounted.deliver(destination)
        return true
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
        let destination: FaceDestination?
        if case .string(let page)? = visiblePageInput?["page"], let mountedDetail, mountedDetail.parent == page {
            destination = mountedDetail.destination
        } else if case .string(let page)? = visiblePageInput?["page"] {
            let item: String?
            if case .string(let value)? = visiblePageInput?["item"] { item = value } else { item = nil }
            destination = .init(page: page, item: item, session: nil, message: nil)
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
        } else {
            detailRemoved(page: page, item: item)
        }
        guard let read = navigationRead, read.detailParent == parent, read.destination.page == page, let readID, readID == navigationReadID,
              appModel?.pendingPageItem == nil, appModel?.pendingMemoryFaceTarget == nil else { return }
        if failure == nil, read.destination.item != nil, item == nil { return }
        finishNavigationRead(observe: mounted?.landingVisible() == true, reason: failure)
    }

    func detailRemoved(page: String, item: String?) {
        if mountedDetail?.destination.page == page, mountedDetail?.destination.item == item { mountedDetail = nil }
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
            read.reports.yield((report, reason))
        } else if let reason {
            read.reports.yield((nil, reason))
        }
        read.reports.finish()
        navigationRead = nil
        navigationReadID = nil
    }
    func replayTour() throws {
        guard let mounted else { throw PartCallError(code: "scene_unmounted", message: "Open the main window before replaying its tour.") }
        mounted.replayTour()
    }
    fileprivate static func landingPage(_ page: QuietPage, item: String?, appModel: AppModel) -> String {
        guard page.navigationItem == .memories, let item, !item.isEmpty else { return page.id }
        if let memory = MemoriesFaceTarget(row: item) { return memory == .graph ? "knowledge" : page.id }
        let parent = SidebarItem.shellHome(for: .memories)?.parent ?? .memories
        guard let tab = SidebarItem.shellHome(for: .knowledge)?.tab,
              item.caseInsensitiveCompare(tab) == .orderedSame || ShellRailTab.match(item, page: parent, layout: appModel.shellLayout) == tab
        else { return page.id }
        return "knowledge"
    }

    func navigate(_ request: FaceNavigationRequest, byPerson: Bool = false, wanted: @MainActor () -> Bool = { true },
                  followed: (@MainActor (String?, String?) -> Void)? = nil) async throws -> FaceReply {
        if followed == nil { FaceFollows.shared.endChoice() }
        let target = request.destination
        var shown = target
        guard let appModel else { throw FaceWireError.disconnected }
        func stillWanted() throws {
            try Task.checkCancellation()
            guard wanted() else { throw PartCallError(code: "navigation_overtaken", message: "The window was taken before this move landed.") }
        }
        if let asked = target.session {
            let generation = appModel.chatSelectionGeneration
            let reply = try await appModel.client.act(.selectConversation(session: asked, userInitiated: byPerson))
            try FaceWindowReply.check(reply)
            guard appModel.chatSelectionGeneration == generation else {
                throw PartCallError(code: "navigation_overtaken", message: "The window was taken before this move landed.")
            }
            let session = if case .accepted(let chosen, _, _) = reply { chosen } else { asked }
            shown.session = session
            appModel.chatSelectionGeneration = UUID()
            appModel.chatSelection.write { appModel.commitChatSessionSelection(session) }
            appModel.pendingChatReveal = target.message.map { TranscriptReveal(session: session, message: $0, passage: target.passage) }
        }
        let destination: NativeAgentNavigationDestination
        var diagnosticsRun: String?
        var pendingPageItem: FaceDestination?
        var detailParent: String?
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
                    try stillWanted()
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
                    try stillWanted()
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
        try stillWanted()
        if request.policy == .quiet {
            let origin = visiblePageID
            finishNavigationRead(observe: false, reason: "A later navigation overtook the destination read.")
            let delivered = deliverQuietly(destination)
            if delivered {
                appModel.pendingPageItem = pendingPageItem
                agentShown = visiblePageInput
                agentLanding = detailParent ?? shown.page
                if let followed { followed(origin, shown.page) } else { FaceFollows.shared.requestedShow() }
            }
            if delivered, let diagnosticsRun { appModel.diagnosticsRunID = diagnosticsRun }
            FaceReports.shared.sceneChanged()
            if request.observeLanding == true, delivered, let sceneID = mounted?.id {
                let id = UUID()
                let (reports, publisher) = AsyncStream<(SceneReport?, String?)>.makeStream()
                navigationRead = (sceneID, shown, detailParent, publisher)
                navigationReadID = id
                defer { if navigationReadID == id { finishNavigationRead(observe: false) } }
                var reader = reports.makeAsyncIterator()
                let (landed, failure) = await reader.next() ?? (nil, nil)
                return .navigation(.init(disposition: .mounted, destination: shown,
                    reason: failure ?? (landed == nil ? "The mounted destination did not finish its read during this call." : nil), landed: landed))
            }
            return .navigation(.init(disposition: delivered ? .mounted : .unavailable, destination: shown,
                                     reason: delivered ? nil : "The main scene is not mounted."))
        }
        appModel.pendingPageItem = pendingPageItem
        let receipt = self.request(destination)
        if !byPerson, receipt == .deliveredToMountedScene {
            agentShown = visiblePageInput
            agentLanding = shown.page
            FaceFollows.shared.requestedShow()
        }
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

@MainActor final class FaceFollows {
    static let shared = FaceFollows()
    private var turn: String?
    private var followed: Set<String> = []
    private var personMovesAtStart = 0
    private var taken = false
    private weak var heldChatSteps: FacePageSession?
    private var beganInChat = false
    private var startingPage: String?
    private var moved = false
    private var placedByAgent = false
    private var moving = false
    private var trial: PresentationOccurrence?
    private var owed: (destination: FaceDestination, turn: String?, attention: FaceAttention?)?

    func receive(_ attention: FaceAttention, appModel: AppModel) {
        if attention.turn != turn {
            endChoice()
            let backToChat = turn != nil && moved && !placedByAgent && beganInChat && allowsMove(appModel)
            turn = attention.turn
            followed = []
            taken = false
            moved = false
            placedByAgent = false
            personMovesAtStart = ApplicationLifetime.shared.personMoves
            let inChat = ApplicationLifetime.shared.currentPage?.item == .chat
            startingPage = backToChat && !inChat ? "chat" : ApplicationLifetime.shared.visiblePageID
            if backToChat, !inChat {
                go(.init(page: "chat", item: nil, session: nil, message: nil), for: turn, appModel: appModel)
            }
            beganInChat = inChat || backToChat
        }
        guard turn != nil, let link = attention.link, !followed.contains(link),
              case .page(let page, let item)? = FaceLink(link) else { return }
        guard allowsMove(appModel) else { return }
        go(.init(page: page, item: item, session: nil, message: nil), for: turn, attention: attention, appModel: appModel)
    }

    func requestedShow() {
        endChoice()
        if turn != nil { placedByAgent = true }
    }

    func endChoice() { trial = nil }

    func chose(_ page: String?, byPerson: Bool) {
        defer { endChoice() }
        let lifetime = ApplicationLifetime.shared
        guard let trial, case .follow(let origin, let landing) = trial.choice,
              let appModel = lifetime.appModel, let turn,
              let active = appModel.turnFace(for: appModel.activeChatSessionId), active.turnID == turn, active.isRunning,
              lifetime.visiblePageID == (trial.withheld ? origin : landing),
              page == (trial.withheld ? landing : origin) else { return }
        trial.displaced(byPerson: byPerson, appModel: appModel)
    }

    func personTyped() {
        if turn != nil || moving {
            trial = nil
            taken = true
        }
    }

    func holdChatSteps(_ session: FacePageSession, held: Bool) {
        if held { heldChatSteps = session }
        else if heldChatSteps === session { clearChatStepsHold() }
    }

    func clearChatStepsHold() { heldChatSteps = nil }

    private func personTook() -> Bool {
        if !taken { taken = ApplicationLifetime.shared.personMoves != personMovesAtStart }
        return taken
    }

    private func allowsMove(_ appModel: AppModel) -> Bool {
        heldChatSteps == nil && appModel.facePreference(WindowFollowsPreference.key, as: Bool.self) == true && !personTook()
    }

    private func go(_ destination: FaceDestination, for owner: String?, attention: FaceAttention? = nil, appModel: AppModel) {
        owed = (destination, owner, attention)
        guard !moving else { return }
        moving = true
        Task { @MainActor [self] in
            while let next = owed {
                owed = nil
                let landing = QuietPages.navigationPage(named: next.destination.page, appModel: appModel).map {
                    ApplicationLifetime.landingPage($0, item: next.destination.item, appModel: appModel)
                } ?? next.destination.page
                let lifetime = ApplicationLifetime.shared
                let candidate: PresentationOccurrence?
                if next.attention != nil, let origin = startingPage, origin != landing, origin == lifetime.visiblePageID {
                    guard let occurrence = PresentationOccurrence(.follow(origin: origin, landing: landing), appModel: appModel) else {
                        endChoice()
                        continue
                    }
                    candidate = occurrence
                } else { candidate = nil }
                @MainActor func wanted() -> Bool {
                    next.turn == self.turn && self.allowsMove(appModel) && (next.attention == nil || !self.placedByAgent)
                        && (candidate?.current(appModel) ?? true)
                }
                if let attention = next.attention, let link = attention.link {
                    guard !followed.contains(link) else { continue }
                    if next.destination.item == nil, attention.session == appModel.activeChatSessionId,
                       ApplicationLifetime.shared.chatIsVisible == true,
                       landing == "chat" { continue }
                }
                guard wanted() else { continue }
                if let candidate, candidate.withheld {
                    trial = candidate
                    if let link = next.attention?.link { followed.insert(link) }
                    continue
                }
                do {
                    _ = try await ApplicationLifetime.shared.navigate(.init(destination: next.destination, policy: .quiet),
                        wanted: wanted, followed: { origin, landing in
                            guard next.turn == self.turn, let link = next.attention?.link else { return }
                            self.followed.insert(link)
                            self.moved = true
                            if let origin, let landing, candidate?.choice == .follow(origin: origin, landing: landing) {
                                self.trial = candidate
                            } else if case .follow(_, let prior)? = self.trial?.choice, prior != landing {
                                self.endChoice()
                            }
                        })
                } catch {
                    ApplicationLifetime.shared.appModel?.setFailureStatus(error, action: "follow the turn's attention")
                }
            }
            moving = false
        }
    }
}

struct FaceAttention: Equatable {
    let session: String?
    let turn: String?
    let link: String?
}

struct FaceFollowsWatcher: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let attention = appModel.turnPart("nowOn", for: appModel.activeChatSessionId) {
            FaceAttention(session: $0?.sessionID, turn: $0?.isRunning == true ? $0?.turnID : nil, link: $0?.nowOn)
        }
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: attention, initial: true) { _, attention in
                FaceFollows.shared.receive(attention, appModel: appModel)
            }
    }
}
