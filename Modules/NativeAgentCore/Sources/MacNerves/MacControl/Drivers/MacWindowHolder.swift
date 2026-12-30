import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `MacWindowHolder.swift` | `MacWindowHolder`: the windows one turn has its hand in, by window number, until that turn's settlement; another turn's act there is told who has it and sends nothing, and a turn answering the user takes it from the agent's other turns |

final class MacWindowHolder: Sendable {
    struct Taken: Error, LocalizedError, Sendable {
        let holder: String
        var errorDescription: String? {
            "\(holder) is working in that window right now, so nothing was sent. It is free when that turn ends; another window is free now."
        }
    }

    private static let holders = Mutex<[Int: MacWindowHolder]>([:])

    let turnID: String
    private let name: String
    private let answersUser: Bool
    private let left = Mutex(false)

    init(turnID: String, name: String, answersUser: Bool) {
        (self.turnID, self.name, self.answersUser) = (turnID, name, answersUser)
    }

    @discardableResult
    func take(_ window: Int) throws(Taken) -> Bool {
        guard window > 0 else { return false }
        var fresh = false
        let other = Self.holders.withLock { holders -> MacWindowHolder? in
            if let other = holders[window], other !== self, other.answersUser || !answersUser { return other }
            if holders[window] !== self, !left.withLock({ $0 }) {
                holders[window] = self
                fresh = true
            }
            return nil
        }
        if let other { throw Taken(holder: other.name) }
        return fresh
    }

    func check(_ window: Int) throws(Taken) {
        let other = Self.holders.withLock { $0[window] }
        if let other, other !== self, other.answersUser || !answersUser { throw Taken(holder: other.name) }
    }

    func leave(_ window: Int) {
        Self.holders.withLock { if $0[window] === self { $0[window] = nil } }
    }

    func settle() {
        Self.holders.withLock { holders in
            left.withLock { $0 = true }
            holders = holders.filter { $0.value !== self }
        }
    }
}
