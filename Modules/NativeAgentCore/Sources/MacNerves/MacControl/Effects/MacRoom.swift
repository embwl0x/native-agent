import AppKit
import ApplicationServices
import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacRoom.swift` | `MacRoom`: the user's room as a turn's hand found it and leaves it, a turn part: the app and window in front and the pointer are noted when the hand is first used and before and after every act; a change is the agent's only when it came during an act, or from an app the agent opened, and the user pressed nothing, any other change becomes the room to keep and is not spoken of; at the end of a call that used the hand one line says what is different because of the agent (its apps still running, its windows still standing, unsaved work, what is in front, a moved pointer) or that nothing is, and the same line is not said twice in a turn |

package final class MacRoom: Sendable {
    package static let key = "room"

    private struct Front: Sendable {
        let pid: Int32
        let app: String
        let window: Int?
        let title: String?

        func isSame(as other: Front) -> Bool { pid == other.pid && (window == nil || other.window == nil || window == other.window) }
        var words: String { app + (MacActClosedLoop.receiptText(title).map { " \"\($0)\"" } ?? "") }
    }

    private struct Sight: Sendable {
        let front: Front?
        let pointer: MacPointerPosition?
        let uptime = ProcessInfo.processInfo.systemUptime
        let at = Date()
    }

    private struct State {
        var kept: Front?
        var last: Sight?
        var changed = false
        var isTheirs = false
        var pointerMoved: Date?
        var calls: Set<String> = []
        var said: String?
    }

    let turnID: String
    private let state = Mutex(State())

    init(turnID: String) { self.turnID = turnID }

    private static func context() -> MacOperationContext { MacOperationContext().with(\.readDeadline, Date().addingTimeInterval(1)) }

    private static func look() -> Sight {
        let front = MacKeyFront.app().map { app -> Front in
            let context = Self.context()
            let main: (Int?, String?)? = PersonOnlyWindows.isOwnProcess(app.pid) ? nil : MacAXExecutionLane.sync {
                MacWindowSurface.current(kAXMainWindowAttribute, of: AXUIElementCreateApplication(app.pid), context)?.first.map {
                    (MacSeat.number(of: $0.element), MacAXAttributeRead.copyString($0.element, kAXTitleAttribute, context: context))
                }
            }
            return Front(pid: app.pid, app: app.localizedName ?? "an app", window: main?.0, title: main?.1)
        }
        return Sight(front: front, pointer: SystemMacPointerPositionSource().currentPosition())
    }

    private static func personActed(since sight: Sight) -> Bool {
        MacPersonInput.hearsPresses ? MacPersonInput.pressed(since: sight.uptime, settle: 0) != nil : MacPersonInput.lastInput >= sight.at
    }

    private func follow(_ now: Sight, acting: Bool) {
        state.withLock { state in
            defer { state.last = now }
            guard let last = state.last else {
                state.kept = now.front
                return
            }
            if let was = last.front, let front = now.front, !front.isSame(as: was) {
                if Self.personActed(since: last) || !acting && !MacOwnWindows.shared.opened(front.pid) { (state.kept, state.isTheirs) = (front, true) }
                else { state.changed = true }
            } else if state.kept == nil { state.kept = now.front }
            let touched = MacPersonInput.lastInput
            if acting, let was = last.pointer, let pointer = now.pointer, pointer != was, touched < last.at { state.pointerMoved = now.at }
            else if let moved = state.pointerMoved, touched > moved { state.pointerMoved = nil }
        }
    }

    func entering(call: String?) {
        follow(Self.look(), acting: false)
        if let call { state.withLock { _ = $0.calls.insert(call) } }
    }

    func leaving() { follow(Self.look(), acting: true) }

    package func telling(_ result: JSONValue, turn: Turn) -> JSONValue {
        guard case .object(var fields) = result, let call = turn.outerInvocationID, state.withLock({ $0.calls.remove(call) }) != nil else { return result }
        follow(Self.look(), acting: false)
        var words = [frontWords].compactMap { $0 }
        if state.withLock({ $0.pointerMoved }) != nil { words.append("I moved the pointer.") }
        words += Self.leftWords(MacOwnWindows.shared.standing(session: turn.verifiedSessionID ?? "", context: Self.context()))
        let line = words.joined(separator: " ")
        let isNew = state.withLock { state in
            defer { state.said = line }
            return state.said != line
        }
        guard isNew else { return result }
        fields[Self.key] = .string(line)
        return .object(fields)
    }

    private var frontWords: String? {
        state.withLock { state in
            guard let kept = state.kept, let now = state.last?.front else { return nil }
            guard now.isSame(as: kept) else { return "\(now.words) is in front now because of me; the user had \(kept.words) there." }
            if state.isTheirs { return nil }
            return state.changed ? "The user's front window is back where it was." : "The user's front window never changed."
        }
    }

    private static func leftWords(_ standing: [MacOwnWindows.Standing]?) -> [String] {
        guard let standing else { return ["What I left open could not be read."] }
        guard !standing.isEmpty else { return ["Nothing of mine is left open."] }
        return standing.map { left in
            let windows = left.windows.joined(separator: ", ")
            return left.opened ? "\(left.app), which I opened, still runs" + (windows.isEmpty ? "." : " with \(windows).")
                : "Still open from me in \(left.app): \(windows)."
        }
    }
}
