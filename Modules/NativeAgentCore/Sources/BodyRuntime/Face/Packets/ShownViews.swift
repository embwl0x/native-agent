import NativeAgentCore
import NativeAgentShared
import Synchronization
// Blueprint: | `ShownViews.swift` | The views a turn's calls have shown, each saved already, that no saved row names yet: a turn part `TurnDispatchClosure.withTurn` makes, filled by a pane.show that opened a new showing and taken by the tool row saved next, whose `views` are then the views' places in the conversation; one whose row reads back as not saved, or that no row took before its turn closed, ends (`Unfiled.end`); a call with no such turn has no row to stand under |

final class ShownViews: NativeAgentCore.TurnPart, Sendable {
    struct Unfiled: Sendable {
        let showing: ConversationPanes.Showing
        let view: ShownView
        let panes: ConversationPanes

        func end() async { await panes.unfiled(showing) }
    }

    static let unset: ShownViews? = nil
    let turn: String
    private let views = Mutex<[Unfiled]>([])

    init(turn: String) { self.turn = turn }

    func add(_ view: Unfiled) { views.withLock { $0.append(view) } }

    func take(session: String? = nil) -> [Unfiled] {
        views.withLock { held in
            let mine = held.filter { session == nil || $0.showing.session == session }
            held.removeAll { session == nil || $0.showing.session == session }
            return mine
        }
    }
}

extension Turn {
    var shownViews: ShownViews? {
        get { self[ShownViews.self].flatMap { $0.turn == id ? $0 : nil } }
        set { self[ShownViews.self] = newValue }
    }
}
