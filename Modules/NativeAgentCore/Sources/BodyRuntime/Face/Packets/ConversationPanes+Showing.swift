import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ConversationPanes+Showing.swift` | `Showing`, the owner of a view's one place: the conversation, the pane's name, this one showing of it and its one state (waiting to come into sight, home in its conversation, out to the desktop or the Work pane, finishing, ended), and when it took that place, changed only through `change`, which refuses a showing that no longer holds its name or its state, so an answer, a move or an ending meant for an older showing never touches a newer one; a show made in a turn is home under its own saved row, taken out only by a place the call gives or by the user (`standing`, the fact every ask about a pane carries to the window), and stays out through a re-show, a show no row can name is out as a window; a watch rests as its line in the card while the HUD is up and at home while it is not, until the user takes it out, which a later watch of it leaves where they put it; the host out means follows the HUD as it comes up and goes (`stance`); Close puts a live view that is out back and otherwise ends it; a conversation keeps its newest 12 views live or waiting at home, whatever their until and beside its watches, the older settling where they are; and a showing whose row was never saved ends |

extension ConversationPanes {
    static let liveInPlace = 12

    struct Showing: Sendable, Equatable {
        enum State: Sendable, Equatable {
            case waiting, home, out(ViewHost), finishing(ViewHost?), ended

            var live: Bool {
                switch self {
                case .home, .out: true
                case .waiting, .finishing, .ended: false
                }
            }

            var host: ViewHost? {
                switch self {
                case .out(let host): host
                case .finishing(let host): host
                case .waiting, .home, .ended: nil
                }
            }

            func leads(to next: State) -> Bool {
                switch (self, next) {
                case (.home, .out), (.home, .finishing), (.out, .home), (.out, .out), (.out, .finishing), (.finishing, .finishing): true
                case (.home, .ended), (.out, .ended), (.finishing, .ended): true
                default: false
                }
            }
        }

        let session: String
        let pane: String
        let id: String
        let turn: String
        var state: State
        var rowed: Bool
        var since = Date()

        var key: String { PageFaceKey.pane(session, pane) }
        var still: StillKey { StillKey(session: session, showing: id) }
        var putsBack: Bool { rowed && state.live && state.host != nil }

        static func == (one: Self, other: Self) -> Bool { one.key == other.key && one.id == other.id && one.state == other.state }
    }

    var host: ViewHost { desktop ? .desktop : .work }

    func holding(_ showing: Showing) -> Pane? { held[showing.key].flatMap { $0.showing.id == showing.id ? $0 : nil } }

    @discardableResult
    func change(_ showing: Showing, to state: Showing.State) -> Pane? {
        guard var pane = held[showing.key], pane.showing == showing, showing.state.leads(to: state) else { return nil }
        if state == .home || pane.showing.state == .home && state.live { pane.showing.since = Date() }
        pane.showing.state = state
        held[showing.key] = state == .ended ? nil : pane
        return pane
    }

    func entering(session: String, pane id: String, turn: Turn, placed: Bool, watch: Bool, waking: Kept? = nil) -> Showing {
        var showing = Showing(session: session, pane: id, id: waking?.showing ?? UUID().uuidString, turn: turn.id, state: .home,
                              rowed: waking.map { $0.showing != nil } ?? (turn.shownViews != nil), since: waking?.since ?? Date())
        showing.state = place(of: showing, placed: placed, watch: watch, waking: waking)
        return showing
    }

    func watched(_ showing: String, placed: Bool, rests: Bool, waking: Kept?) -> (watch: Bool, taken: Bool) {
        let taken = waking?.taken ?? held[showing]?.taken ?? false
        return (!taken && !placed && (rests || (waking?.watch ?? held[showing]?.watch ?? false)), taken)
    }

    func resting(_ rowed: Bool) -> Showing.State { desktop ? .out(.card) : rowed ? .home : .out(.work) }

    func place(of showing: Showing, placed: Bool, watch: Bool, waking: Kept?) -> Showing.State {
        if watch { return resting(showing.rowed) }
        let stood = waking.map { comesOut($0) } ?? (held[showing.key]?.showing.state.host != nil)
        return !showing.rowed || placed || stood ? .out(host) : .home
    }

    func move(_ showing: Showing, to state: Showing.State, taken: Bool = false) async -> Bool {
        guard var pane = change(showing, to: state) else { return false }
        if taken {
            (pane.watch, pane.taken) = (false, true)
            held[pane.key] = pane
        }
        remember(pane)
        await publish(pane.showing, moved: true)
        if state == .home { await settleOlder(in: showing.session) }
        return true
    }

    @discardableResult
    func shut(_ showing: Showing) async -> Bool {
        if showing.putsBack, var pane = held[showing.key], pane.showing == showing {
            (pane.watch, pane.taken) = (false, false)
            held[showing.key] = pane
            return await move(showing, to: .home)
        }
        return await end(showing)
    }

    @discardableResult
    func end(_ showing: Showing, drawing: Bool = true) async -> Bool {
        if showing.state == .waiting {
            guard !shutKept(where: { $0.key == showing.key && $0.showing == showing.id && held[$0.key] == nil }).isEmpty else { return false }
            tellSettled(showing.session)
            return true
        }
        guard let pane = change(showing, to: .ended) else { return false }
        gates[showing.key] = nil
        admitting[showing.key] = nil
        pane.expiry?.cancel()
        if drawing { drawLast(pane) }
        forgetKept { $0.key == showing.key }
        listenForEnds()
        await settle { [self] in
            await live.withdraw(page: showing.key, owner: showing.id)
            if drawing, showing.rowed { await stillsSaved() }
            await pages.retireTransient(page: showing.key, version: showing.id)
        }
        for other in held.values where other.published?.livesRefused == true { await publish(other.showing, readmit: true) }
        return true
    }

    func settleOlder(in session: String) async {
        let home = panes(in: session).filter { $0.showing.state == .home && !$0.watch }.map(\.showing)
            + waiting(in: session).filter { !comesOut($0) && $0.watch != true }.map(\.standing)
        for showing in home.sorted(by: { $0.since < $1.since }).dropLast(Self.liveInPlace) { await end(showing) }
    }

    func takesOut(session: String, id: String, placed: Bool, turn: Turn) -> Bool {
        placed || turn.shownViews == nil || isOut(session: session, id: id)
    }

    func isOut(session: String, id given: String) -> Bool {
        let id = given.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pane = current(session, id) { return pane.showing.state.host.map { $0 != .card } ?? false }
        return waiting(in: session).first { $0.id == id }.map { $0.watch != true && comesOut($0) } ?? false
    }

    func standing(session: String, id: String) -> PaneRoom.Standing? {
        current(session, id).map { PaneRoom.Standing(id: $0.id, host: $0.showing.state.host) }
    }

    public func hud(up: Bool, frame: @Sendable (PaneRoom.Ask) async -> Void) async {
        desktop = up
        for pane in held.values.sorted(by: { $0.showing.since < $1.showing.since }) {
            guard let next = stance(of: pane), next != pane.showing.state else { continue }
            _ = await move(pane.showing, to: next)
        }
        if up { await restore(frame: frame) }
    }

    private func stance(of pane: Pane) -> Showing.State? {
        switch pane.showing.state {
        case .home, .out: pane.watch ? resting(pane.showing.rowed) : pane.showing.state.host == nil ? nil : .out(host)
        case .finishing(let stood): stood == nil ? nil : .finishing(host)
        case .waiting, .ended: nil
        }
    }

    func unfiled(_ showing: Showing) async {
        if let pane = holding(showing) { await end(pane.showing, drawing: false) }
        await deleteStill(showing)
    }

    func retire(session: String) async {
        for pane in panes(in: session) { await end(pane.showing, drawing: false) }
        forgetKept { $0.session == session }
        await forgetStills { $0.session == session }
        archiving.remove(session)
    }

    func cleared(session: String) async {
        for showing in panes(in: session).map(\.showing) {
            if showing.state.host == nil { await end(showing, drawing: false) }
            else if var pane = holding(showing) {
                pane.showing.rowed = false
                held[showing.key] = pane
                remember(pane)
                await publish(pane.showing, moved: true)
            }
        }
        shutKept { $0.session == session && $0.showing != nil && !comesOut($0) }
        await deleteStills(session: session)
    }
}
