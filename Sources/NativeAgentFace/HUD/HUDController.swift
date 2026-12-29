// Blueprint: | `HUDController.swift` | `HUDController`: HUD mode entry (telling the body it is up, so the panes out on the desktop, those resting in the card and those kept until closed come back, each opened quietly where and how deep the user last left it) and exit (a carry ended, the body told, and the Work pane turned to its Pane tab when a pane out of the open conversation showed in its own window, so the pane continues there); the panes' panels, each made, set down (`stand`), brought forward (`present`), put away with all it holds (`putAway`: it only leaves the screen) and let go (`close`: its destinations closed first, its window and view gone once it has left, a leaving page or Work pane drawing what it showed until then), all through `HUDMotion`; the chat's panel made and placed as the HUD comes up and closed only with it; the windows that have had the keyboard, in order, each gone from that with its window (`keyed`); what the HUD holds while it is up: every pane's standing and their depth, read from `HUDLayout` at entry (an unreadable record, bytes that do not decode or a value of another type, left untouched: entry locked with the chat away, said on the places, nothing written until a clean reopen), the chat, the page and its peek, the Work pane, the places, and the views resting in the card with the one out of it, each owned by its own extension; the HUD's glass look (the standing `nativeagent.hudGlass` preference); and the app's notices its owners judge by: windows moving, resizing and being covered, the transcript's own layout, displays, Spaces, sleep and the app in front |

import AppKit
import NativeAgentShared
import Observation
import SwiftUI

@MainActor
@Observable
final class HUDController {
    static let shared = HUDController()
    static let inset: CGFloat = 16
    static let keptPrefix = "page/"

    private(set) var isOn = false
    var chat = HUDChat.away { didSet { if chat != .away { chatDrawn = chat } } }
    private(set) var chatDrawn = HUDChat.small
    var chatTyping = false
    @ObservationIgnored var handedOver: HUDHandOver?
    var morningOffered = false
    var heard: HUDHeard?
    var replyWaiting: HUDReply? {
        guard isOn, let heard, heard.session == appModel?.activeChatSessionId else { return nil }
        return heard.waiting
    }
    var replyShown: HUDReply?
    var watches: [HUDWatch] = []
    var visit: HUDVisit?
    var palette: CommandPaletteModel?
    var page: HUDPage?
    var peek: HUDPage?
    var work: WorkPaneTab?
    var placesOpen = false
    var placesKept = false
    var placesShown = false { didSet { placesReshaped() } }
    var placesUnfold: CGFloat = 0 { didSet { placesReshaped() } }
    var placesHeld: CGFloat?
    var growsUp: Set<HUDPane> = [] { didSet { placesReshaped() } }
    private(set) var layoutUnreadable = false
    var parting: HUDPage?

    var shown: HUDPage? { peek ?? page ?? parting }

    var glass: GlassLook? { appModel?.facePreference(GlassLook.key, as: String.self).flatMap(GlassLook.init(stored:)) }

    @ObservationIgnored weak var appModel: AppModel?
    @ObservationIgnored var panels: [HUDPane: HUDPanel] = [:]
    @ObservationIgnored private var hiddenMain: NSWindow?
    @ObservationIgnored var standings: [String: HUDStanding] = [:]
    @ObservationIgnored var order: [String] = []
    @ObservationIgnored var lastPlaces: [ShellSurface: ShellRailRow] = [:]
    @ObservationIgnored var frames: [HUDPane: NSRect] = [:]
    @ObservationIgnored var asked: [String: PaneRoom.Ask] = [:]
    @ObservationIgnored var stages: [HUDPane: PageSheetStage] = [:]
    @ObservationIgnored private var modeChanges: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored var lastInside: (point: NSPoint, pane: HUDPane)?
    @ObservationIgnored var grace: (timer: Timer, from: NSPoint)?
    @ObservationIgnored var unfolding: HUDPresenceAnimator?
    @ObservationIgnored var placesFrame: CGRect = .zero { didSet { placesReshaped() } }
    @ObservationIgnored var placesCard: CGFloat = 0 { didSet { placesReshaped() } }
    @ObservationIgnored var placesHolds: [UUID: CGFloat] = [:]
    @ObservationIgnored var peekActed = false
    @ObservationIgnored private(set) var chatTranscript = TranscriptDocumentHandle()
    @ObservationIgnored var chatComposer: CGFloat = 100 { didSet { if chatComposer != oldValue { hugChatSoon() } } }
    @ObservationIgnored var chatHugs = false
    @ObservationIgnored var chatPutAway = false
    @ObservationIgnored var chatOwesWay = false
    @ObservationIgnored var smallPath: (frame: NSRect, up: Bool)?
    @ObservationIgnored var smallRight: Bool?
    @ObservationIgnored var smallSize: NSSize?
    @ObservationIgnored var asleep = false {
        didSet { for panel in panels.values { panel.showGlass() } }
    }
    @ObservationIgnored var chatCovered = false
    @ObservationIgnored var sights: [HUDReadable: HUDSight] = [:]
    @ObservationIgnored var frontApp: NSRunningApplication?
    @ObservationIgnored var keyed: [HUDPanel] = []
    @ObservationIgnored var readings: [HUDReadable: Timer] = [:]
    @ObservationIgnored var userAway = false
    @ObservationIgnored var lines: [String: HUDWatched] = [:]
    @ObservationIgnored var linesDrawn: [String: HUDWatched] = [:]
    @ObservationIgnored var calmRead: Set<String> = []
    @ObservationIgnored var visitCovered = false
    @ObservationIgnored var cardCovered = false
    @ObservationIgnored var visitRight: Bool?

    private init() {}

    func attach(appModel: AppModel) {
        guard self.appModel == nil else { return }
        self.appModel = appModel
        let modes = Observations { [weak appModel] in appModel?.facePreference(SimpleViewMode.key, as: String.self) }
        modeChanges = Task { [weak self] in
            for await mode in modes {
                guard !Task.isCancelled, let self else { return }
                guard let mode else { continue }
                if mode == SimpleViewMode.hud { enter() } else { leave() }
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { notice in
                guard let window = notice.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    guard window === ShotgunController.mainWindow() else { return }
                    HUDController.shared.mainWindowArrived(window)
                }
            },
            center.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) { notice in
                guard let window = notice.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    guard let panel = window as? HUDPanel else { return }
                    panel.paneMoved()
                    HUDController.shared.contentResized(panel)
                }
            },
            center.addObserver(forName: NSView.frameDidChangeNotification, object: nil, queue: .main) { notice in
                guard let text = notice.object as? TranscriptTextView else { return }
                MainActor.assumeIsolated {
                    let hud = HUDController.shared
                    if hud.chat == .small, text.window === hud.panels[.chat] { hud.hugChatSoon() }
                }
            },
            center.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: .main) { notice in
                guard let window = notice.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    guard let panel = window as? HUDPanel else { return }
                    panel.paneMoved()
                    HUDController.shared.frames[panel.pane] = panel.frame
                    if panel.pane == .presence || panel.pane == .page { HUDController.shared.placesMoved() }
                }
            },
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { notice in
                guard let window = notice.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    let hud = HUDController.shared
                    guard let panel = window as? HUDPanel else { return }
                    panel.showGlass()
                    if panel.pane == .chat || panel.pane == .presence || hud.visits(panel.pane) { hud.judgeSeen() }
                }
            },
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { HUDController.shared.screensChanged() }
            },
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { notice in
                let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    HUDController.shared.cameForward(app)
                    HUDController.shared.judgeCover()
                }
            },
        ] + placesObservers() + coverObservers()
        hearPalette()
    }

    func mainWindowArrived(_ window: NSWindow) {
        guard isOn else { return }
        hiddenMain = window
        window.orderOut(nil)
    }

    private func enter() {
        guard !isOn, appModel != nil else { return }
        isOn = true
        panels = panels.filter { !HUDMotion.leaving($0.value) }
        stages = [:]
        parting = nil
        work = nil
        let saved = HUDLayout.load()
        layoutUnreadable = saved == nil
        let layout = saved ?? HUDLayout(locked: true)
        standings = layout.panes
        order = layout.order ?? []
        HUDMotion.locked = layout.locked
        chat = layout.chatFolded ? .away : .full
        if chat == .away { chatDrawn = chatRest ?? .small }
        heard = nil
        chatPutAway = false
        frontApp = nil
        cameForward(NSWorkspace.shared.frontmostApplication)
        HUDMotion.onLanding = { HUDController.shared.landed($0) }
        if let main = ShotgunController.shared.yieldHiddenMain() ?? ShotgunController.mainWindow() { mainWindowArrived(main) }
        ApplicationLifetime.shared.activateMainWindow()
        HUDScrollerWatch.shared.start()
        stand(.presence)
        stand(.chat)
        RendererProtection.shared.publish()
        HUDTouch.shared.open()
        if let client = appModel?.client { Task { _ = try? await client.act(.hud(up: true)) } }
    }

    var visiblePanels: [HUDPanel] { panels.values.filter { $0.isVisible && $0.opening == nil && !HUDMotion.leaving($0) } }

    private func leave() {
        guard isOn else { return }
        ViewCarry.cancel()
        RowCarry.cancel()
        isOn = false
        HUDTouch.shared.close()
        HUDScrollerWatch.shared.stop()
        for panel in Array(panels.values) { panel.dropHand() }
        if let session = appModel?.activeChatSessionId, WorkPaneState.shared.panes[session]?.contains(where: { pane in
            visiblePanels.contains { $0.pane == .own(PageFaceKey.pane(session, pane)) }
        }) == true {
            WorkPaneState.shared.agentShow(.pane)
        }
        if let client = appModel?.client { Task { _ = try? await client.act(.hud(up: false)) } }
        parting = shown
        for pane in Array(panels.keys) { close(pane) }
        HUDMotion.onLanding = nil
        page = nil
        peek = nil
        placesOpen = false
        placesKept = false
        lastInside = nil
        endGrace()
        unfolding?.cancel()
        unfolding = nil
        placesUnfold = 0
        placesShown = false
        placesHeld = nil
        placesHolds = [:]
        peekActed = false
        endReadings()
        visit = nil
        visitRight = nil
        watches = []
        (lines, linesDrawn, calmRead) = ([:], [:], [])
        morningOffered = false
        heard = nil
        smallPath = nil
        smallSize = nil
        keyed = []
        chatTyping = false
        handedOver = nil
        chatTranscript = TranscriptDocumentHandle()
        let main = hiddenMain ?? ShotgunController.mainWindow()
        hiddenMain = nil
        if let main {
            main.alphaValue = 1
            WindowFrame.fit(main)
            NSApp.activate()
            main.makeKeyAndOrderFront(nil)
        } else {
            ApplicationLifetime.shared.activateMainWindow()
        }
        RendererProtection.shared.publish()
    }

    func toggleLock() {
        for panel in Array(panels.values) { panel.endHand() }
        HUDMotion.locked.toggle()
        saveLayout()
    }

    func show(_ pane: HUDPane, yielding: Bool = false) {
        guard isOn, let appModel else { return }
        let panel = panels[pane] ?? make(pane, appModel: appModel)
        if !panel.isVisible { place(panel) }
        if pane != .chat, folded(panel) { return unfold(pane, keys: false) }
        present(panel, yielding: yielding)
        if pane == .page { smallMakesWay() }
    }

    func stand(_ pane: HUDPane, at frame: NSRect? = nil) {
        guard let appModel else { return }
        let panel = panels[pane] ?? make(pane, appModel: appModel)
        place(panel, at: frame)
        if pane == .chat {
            panel.lift.anchor = folded(panel) ? nil : cardward(panel.paneFrame)
            if chat == .away, chatRest == nil { return panel.settleLayout() }
        }
        seat(panel)
    }

    func present(_ panel: HUDPanel, yielding: Bool = false) {
        if panel.pane == .chat { panel.lift.anchor = cardward(panel.paneFrame) }
        raised(panel.pane)
        HUDMotion.arrive(panel) { front(panel) }
        if yielding { HUDTouch.shared.yield(panel) }
        HUDTouch.shared.follow()
    }

    func make(_ pane: HUDPane, appModel: AppModel) -> HUDPanel {
        let content: AnyView = switch pane {
        case .presence: AnyView(HUDPresencePane())
        case .chat: AnyView(HUDChatPane())
        case .palette: AnyView(HUDPalettePane())
        case .page: AnyView(HUDPagePane())
        case .work: AnyView(HUDWorkPane())
        case .own(let key): AnyView(HUDOwnPane(key: key))
        }
        let size: NSSize? = switch pane {
        case .page: pageSize()
        case .own(let key): ownSize(key)
        case .work: ownSize(HUDPane.work.key)
        default: nil
        }
        let panel = HUDPanel(pane: pane, content: content.environment(appModel).environment(\.faceTakesOut, RowCarry.door).macFaceStyle(), size: size)
        panels[pane] = panel
        return panel
    }

    func close(_ pane: HUDPane) {
        guard let panel = panels[pane] else { return }
        stages[pane]?.closeAll()
        panel.drew(why: "its window closed before its height settled")
        panel.opening = nil
        panel.owed = nil
        putAway(panel) {
            let hud = HUDController.shared
            if hud.panels[pane] === panel {
                hud.panels[pane] = nil
                hud.stages[pane] = nil
                hud.parted(pane)
            }
            hud.keyed.removeAll { $0 === panel }
            panel.contentView = nil
            panel.close()
        }
    }

    func putAway(_ panel: HUDPanel, then done: (@MainActor () -> Void)? = nil) {
        RendererProtection.shared.release(panel)
        panel.dropHand()
        frames[panel.pane] = nil
        if panel.pane == .page || panel.pane == .presence { placesMoved() }
        HUDMotion.depart(panel) {
            panel.orderOut(nil)
            done?()
            RendererProtection.shared.publish()
        }
        if isOn, panel.lift.away { settleOrbs() }
        if isOn, panel.pane == .page { smallMakesWay() }
        HUDTouch.shared.follow()
        regrow()
    }

    private func parted(_ pane: HUDPane) {
        switch pane {
        case .page: parting = nil
        case .palette: palette = nil
        case .work: work = nil
        default: break
        }
    }
}
