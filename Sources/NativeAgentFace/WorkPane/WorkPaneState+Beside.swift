import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `WorkPaneState+Beside.swift` | Following is showing beside, never going: the page or item the open conversation's running turn is on (`BesideAttention`, read from its `nowOn`) stands in the Work pane while "The window follows me" is on and the HUD is not up, and what stood there comes back when the turn ends or its attention leaves; only where the pane fits beside a whole transcript column (`room`, said by the chat), so no line of it moves; the user's hand wins for the turn: a pane they closed, opened, pressed or have the keyboard in is theirs, and the thing they look at and a pane they took out never give way |

struct BesidePlace: Hashable {
    let page: String
    let item: String?
    let title: String

    @MainActor init?(_ link: String, appModel: AppModel) {
        guard case .page(let named, let item)? = FaceLink(link), item.flatMap(PageFaceKey.madeRef) == nil,
              let found = QuietPages.navigationPage(named: named, appModel: appModel), found.navigationItem != .chat else { return nil }
        let isNested = item != nil && [.knowledge, .dreams].contains(found.navigationItem)
        let page = isNested ? found.id : SidebarItem.doorPage(found.navigationItem) ?? found.id
        self.page = page
        self.item = page == found.id ? item : nil
        title = QuietPages.page(named: page)?.title ?? found.title
    }

    var link: String { "page:" + page + (item.map { "/" + $0 } ?? "") }
}

struct BesideAttention: Equatable {
    let session: String
    let turn: String
    let place: BesidePlace
}

extension WorkPaneState {
    struct Held {
        let isOpen: Bool
        let transient: Bool
        let tab: WorkPaneTab
    }

    func place(in session: String) -> BesidePlace? {
        if case .page(let place) = tab { return place }
        return attention?.session == session ? attention?.place : nil
    }

    func attend(_ now: BesideAttention?, room: Bool) {
        let before = attention
        if before != now { attention = now }
        guard let now, room, !userClosed(turnID: now.turn), !handled.contains(now.turn) else {
            return putBack()
        }
        guard held == nil ? givesWay : before != now else { return }
        if held != nil, holdsKeyboard { return take() }
        NativeAgentMotion.show(.arrived, by: .world) {
            if held == nil {
                held = Held(isOpen: isOpen, transient: transient, tab: behind ?? tab)
                if !isOpen { transient = true }
            }
            tab = .page(now.place)
            isOpen = true
        }
    }

    func putBack() {
        guard let before = held else { return }
        if holdsKeyboard { return take() }
        held = nil
        NativeAgentMotion.show(.left, by: .world) {
            if before.isOpen { tab = before.tab } else { behind = before.tab }
            transient = before.transient
            isOpen = before.isOpen
        }
    }

    func take() {
        settle()
        transient = false
    }

    func settle() {
        held = nil
        if let attention { handled.insert(attention.turn) }
        if let running = ApplicationLifetime.shared.appModel?.turnSessionsFace?.activeTurnIDs.values { handled.formUnion(running) }
    }

    private var givesWay: Bool {
        guard isOpen else { return true }
        return tab.kind != .look && tab.kind != .pane && !holdsKeyboard
    }

    private var holdsKeyboard: Bool {
        guard isOpen, let width = mountedWidth, let window = ShotgunController.mainWindow(), let content = window.contentView,
              let writing = window.firstResponder as? NSView else { return false }
        return writing.convert(writing.bounds, to: content).minX >= content.bounds.width - width
    }
}

struct BesideWatcher: View {
    let room: Bool
    @Environment(AppModel.self) private var appModel

    private struct Reading: Equatable {
        let now: BesideAttention?
        let room: Bool
    }

    var body: some View {
        let session = appModel.activeChatSessionId
        let on = appModel.turnPart("nowOn", for: session) { $0?.nowOn == nil ? [] : [$0?.turnID, $0?.nowOn] }
        let follows = appModel.facePreference(WindowFollowsPreference.key, as: Bool.self) == true
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: Reading(now: follows ? attention(on, in: session) : nil, room: room), initial: true) { _, next in
                WorkPaneState.shared.attend(next.now, room: next.room)
            }
    }

    private func attention(_ on: [String?], in session: String) -> BesideAttention? {
        guard on.count == 2, let turn = on[0], let link = on[1], let place = BesidePlace(link, appModel: appModel) else { return nil }
        return BesideAttention(session: session, turn: turn, place: place)
    }
}
