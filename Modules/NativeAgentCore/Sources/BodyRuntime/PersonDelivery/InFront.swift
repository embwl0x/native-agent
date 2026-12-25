import Foundation
import MacNerves
import NativeAgentShared
import SenseCore
import Synchronization
// Blueprint: | `InFront.swift` | `InFront`: the conversations drawn on this Mac's screen now, each window's own, with the replies on the screen, each since when, and those that left it after the user touched the Mac, until that is kept |

public final class InFront: Sendable {
    public static let shared = InFront()

    struct DidChange: BodySignal {}

    struct Look: Sendable, Equatable {
        let session: String
        let message: String
        let ended: Bool
        let since: Date
        var touched: Date?
    }

    private struct Sight {
        let session: String
        var messages: [String: Look] = [:]
    }

    private struct State {
        var sights: [UUID: Sight] = [:]
        var left: [Look] = []

        mutating func leave(_ messages: some Sequence<Look>, touched: Date) {
            for var look in messages where touched > look.since {
                look.touched = touched
                left.append(look)
            }
        }
    }

    private let held = Mutex(State())

    var looks: [Look] {
        held.withLock { state in
            state.left + state.sights.values.flatMap { $0.messages.values }
        }
    }

    func holds(_ session: String) -> Bool { held.withLock { $0.sights.values.contains { $0.session == session } } }

    func shows(_ matter: Experience) -> Bool {
        held.withLock { $0.sights.values.contains { $0.messages.keys.contains { ForPerson.tells(matter, $0) } } }
    }

    public func show(_ session: String, messages: Set<String>, ended: Set<String>, reader: UUID) {
        let touched = MacPersonInput.lastInput
        change { state in
            let last = state.sights[reader], now = Date()
            let next = Dictionary(uniqueKeysWithValues: messages.map { message in
                let old = last?.messages[message]
                let complete = ended.contains(message)
                if let old, old.session == session, old.ended == complete { return (message, old) }
                return (message, Look(session: session, message: message, ended: complete, since: now))
            })
            guard last?.session != session || last?.messages != next else { return false }
            if let last { state.leave(last.messages.values.filter { next[$0.message] != $0 }, touched: touched) }
            state.sights[reader] = Sight(session: session, messages: next)
            return true
        }
    }

    public func hide(_ readers: some Sequence<UUID>) {
        let touched = MacPersonInput.lastInput
        change { state in
            readers.reduce(false) { gone, reader in
                guard let last = state.sights.removeValue(forKey: reader) else { return gone }
                state.leave(last.messages.values, touched: touched)
                return true
            }
        }
    }

    func kept(_ looks: [Look]) {
        held.withLock { state in state.left.removeAll { looks.contains($0) } }
    }

    private func change(_ body: (inout State) -> Bool) {
        guard held.withLock({ body(&$0) }) else { return }
        NotificationCenter.default.post(DidChange())
    }
}
