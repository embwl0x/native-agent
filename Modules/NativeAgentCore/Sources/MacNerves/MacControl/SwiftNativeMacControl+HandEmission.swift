import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SwiftNativeMacControl+HandEmission.swift` | Deliver hand events under driver and watched-window checks |

extension SwiftNativeMacControl {
    func executeHand(
        _ plan: [MacHandStep], action: String, body: [String: JSONValue] = [:], toPid: Int32? = nil,
        turn: Turn, context: MacOperationContext, prepare: (inout MacHandStep) async -> MacControlResult? = { _ in nil }) async -> (emitted: Int, recovery: Int,
            refusal: MacControlResult?) {
        var emitted = 0
        // The driver keeps what is held (releaseHeldInputs); a post here only counts.
        func recordPost(_ step: MacHandStep) {
            if case .wait = step { return }
            emitted += 1
        }
        func stopped(_ refusal: MacControlResult) -> (Int, Int, MacControlResult?) {
            let recovered = context.driver?.releaseHeldInputs() ?? 0
            return (emitted, recovered - context.inputStartCounts.recovery, refusal)
        }
        func cancelled() -> MacControlResult {
            injectionRefusal(action: action, error: action == "hand" ? "gesture_cancelled" : "cancelled", extra: [
                "status": .string(action == "hand" ? "interrupted" : "cancelled"),
                "verified": .bool(false),
                "guidance": .string("""
                    Cancellation stopped further input. Already emitted input was not undone; observe the current screen before any further action.
                    """),
            ])
        }
        for var step in plan {
            if Task.isCancelled { return stopped(cancelled()) }
            if let refusal = await attentionActionRefusal(action: action, body: body, turn: turn, context: context) { return stopped(refusal) }
            if let refusal = await prepare(&step) { return stopped(refusal) }
            if Task.isCancelled { return stopped(cancelled()) }
            let postedBefore = context.driver?.inputCount ?? 0
            do {
                switch step {
                case .key(let event):
                    // A read-scroll exemption belongs to its navigation, never to an arbitrary chord wrapped around it by `holding`.
                    let posted = try await context.holding(\.looking, context.looking && MacAppActGate.holdingAllowsLooking(body)) { context in
                        try await eventSink.send(key: event, toPid: toPid, turn: turn, context: context)
                    }
                    guard posted else {
                        if let refusal = context.driver?.takeAppActRefusal() { return stopped(refusal.result(action: action)) }
                        if Task.isCancelled { return stopped(cancelled()) }
                        return stopped(injectionRefusal(action: action, error: toPid == nil ? "key_not_posted" : "needs_front"))
                    }
                case .mouse(let event):
                    try await eventSink.send(mouse: event, turn: turn, context: context)
                case .scroll(let event):
                    try await eventSink.send(scroll: event, turn: turn, context: context)
                case .wait(let duration):
                    guard duration > .zero else { continue }
                    let binding = context.driver
                    let store = attentionStore
                    do {
                        try await withThrowingTaskGroup(of: Void.self) { group in
                            group.addTask { try await Task.sleep(for: duration) }
                            group.addTask {
                                for await _ in await store.driverChanges() {
                                    if binding?.allowsAction(context: context) != true { return }
                                }
                            }
                            _ = try await group.next()
                            group.cancelAll()
                        }
                    } catch { return stopped(cancelled()) }
                    if let refusal = await attentionActionRefusal(action: action, body: body, turn: turn, context: context) { return stopped(refusal) }
                }
            } catch is CancellationError {
                return stopped(cancelled())
            } catch {
                // The sink records the post before restoring the windows, which can fail after input has left the hand.
                if (context.driver?.inputCount ?? 0) > postedBefore { recordPost(step) }
                return stopped(injectionRefusal(action: action, error: "window_motor_unconfirmed", extra: [
                    "message": .string(error.localizedDescription), "effects": .string(emitted > 0 ? "unknown" : "none")]))
            }
            recordPost(step)
            if let refusal = context.driver?.takeAppActRefusal() { return stopped(refusal.result(action: action)) }
        }
        return Task.isCancelled ? stopped(cancelled()) : (emitted, 0, nil)
    }

    /// Recheck each watch event against the live window: pointer input must hit its topmost frame, and keys must reach its focused app/window.
    func watchedWindowMiss(_ step: MacHandStep, window number: Int, pid: Int32, context: MacOperationContext) -> String? {
        let windows = SystemMacVisualObstructionProbe.windows()
        switch step {
        case .mouse(let event):
            let hit = SystemMacVisualObstructionProbe.topmost(in: windows, x: event.x, y: event.y)
            guard hit?.number != number else { return nil }
            return "covered: " + (hit.map { "\($0.ownerName)'s window \($0.number)" } ?? "no window") + " is at that point, not the watched one"
        case .key(let event) where event.down:
            // The focused window is the app's one live window at that frame; two at the same frame cannot be told apart, so that refuses too.
            let focused = accessibilityActSource(context: context).focusedWindow(pid: pid, context: context)?.identity.frame
            let matches = focused.map { focused in windows.filter { window in
                window.ownerPID == pid && window.layer == 0
                    && abs(focused.x - window.frame.x) <= 2 && abs(focused.y - window.frame.y) <= 2
                    && abs(focused.w - window.frame.w) <= 2 && abs(focused.h - window.frame.h) <= 2
            } } ?? []
            guard matches.count == 1, matches[0].number == number else {
                return "front_changed: another window has the keyboard focus, not the watched one"
            }
            return nil
        // A key-up types nothing anywhere and releases what the watch holds.
        case .key, .scroll, .wait: return nil
        }
    }
}
