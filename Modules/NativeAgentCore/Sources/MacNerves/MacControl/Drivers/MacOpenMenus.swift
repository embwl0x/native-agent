import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `MacOpenMenus.swift` | `MacOpenMenus`: the menus one turn opened, by window number, each with the seat that keeps its app active while it is up; a menu that was open before the act is not in it, and the turn's settlement closes what is left |

final class MacOpenMenus: Sendable {
    let turnID: String
    private let held = Mutex<[pid_t: (seat: MacSeat, menus: Set<Int>)]>([:])

    init(turnID: String) { self.turnID = turnID }

    func hold(_ opened: Set<Int>, of seat: MacSeat) -> Bool {
        let showing = MacSeat.menus(of: seat.pid)
        return held.withLock { held in
            let menus = (held[seat.pid]?.menus ?? []).union(opened).intersection(showing)
            held[seat.pid] = menus.isEmpty ? nil : (seat: seat, menus: menus)
            return !menus.isEmpty
        }
    }

    func settle(closing: Bool = false) {
        let ended = held.withLock { held in
            let ended = held.values.filter { closing || $0.menus.isDisjoint(with: MacSeat.menus(of: $0.seat.pid)) }
            for (seat, _) in ended { held[seat.pid] = nil }
            return ended
        }
        for (seat, menus) in ended {
            if closing { for menu in menus { MacSeat.closeMenu(menu, of: seat.pid) } }
            seat.deactivate()
        }
    }
}
