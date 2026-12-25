import Foundation
import NativeAgentCore
import NativeAgentShared
import Synchronization
// Blueprint: | `PaneLooks.swift` | The last drawing of each pane or page, by width for a group of previews, seen in this turn (`PaneLooks`, a turn part `TurnDispatchClosure.withTurn` makes and clears): the very face, surface and width it was drawn at, and how far down it has been seen, so pane.look with next draws the next part of that same drawing |

final class PaneLooks: NativeAgentCore.TurnPart, Sendable {
    struct Look: Sendable {
        let key: String
        var request: PaneDrawRequest
        let measure: String
        let title: String
        let words: String
        let preview: UUID?
        var tried: Bool { preview != nil }
        let revision: String?
        var to: Double
        var whole: Double
    }

    static let unset: PaneLooks? = nil
    static let overlap = 40.0
    let turn: String
    private let looks = Mutex<[Look]>([])

    init(turn: String) { self.turn = turn }

    func hold(_ look: Look) {
        looks.withLock { held in
            held.removeAll {
                $0.key == look.key && (look.preview == nil || $0.preview != look.preview || $0.request.width == look.request.width)
            }
            held.append(look)
        }
    }

    func last(_ key: String?, width: Double?) -> Look? {
        looks.withLock { held in held.last { (key == nil || $0.key == key) && (width == nil || $0.request.width == width) } }
    }
    func clear() { looks.withLock { $0 = [] } }
}

extension Turn {
    var paneLooks: PaneLooks? {
        get { self[PaneLooks.self].flatMap { $0.turn == id ? $0 : nil } }
        set { self[PaneLooks.self] = newValue }
    }
}
