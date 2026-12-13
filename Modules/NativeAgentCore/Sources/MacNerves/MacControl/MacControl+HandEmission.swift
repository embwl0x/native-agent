import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacControl+HandEmission.swift` | Deliver hand events under driver and watched-window checks |

extension MacControl {
    func handInputCounts(context: MacOperationContext) -> (posted: Int, recovery: Int) {
        guard let driver = context.driver else { return (0, 0) }
        return (driver.inputCount - context.inputStartCounts.requested, driver.recoveryEventCount - context.inputStartCounts.recovery)
    }

    func executeHand(
        _ plan: [MacHandStep], action: String, body: [String: JSONValue] = [:], toPid: Int32? = nil,
        turn: Turn, context: MacOperationContext, prepare: (inout MacHandStep) async -> MacControlResult? = { _ in nil }) async -> (emitted: Int, recovery: Int,
            refusal: MacControlResult?) {
        let start = handInputCounts(context: context).posted
        func result(_ refusal: MacControlResult?) -> (Int, Int, MacControlResult?) {
            let counts = handInputCounts(context: context)
            return (counts.posted - start, counts.recovery, refusal)
        }
        func stopped(_ refusal: MacControlResult) -> (Int, Int, MacControlResult?) {
            context.driver?.releaseHeldInputs()
            return result(refusal)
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
            do {
                switch step {
                case .key(let event):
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
                let posted = handInputCounts(context: context).posted > start
                return stopped(injectionRefusal(action: action, error: "window_motor_unconfirmed", extra: [
                    "message": .string(error.localizedDescription), "effects": .string(posted ? "unknown" : "none")]))
            }
            if let refusal = context.driver?.takeAppActRefusal() { return stopped(refusal.result(action: action)) }
        }
        return Task.isCancelled ? stopped(cancelled()) : result(nil)
    }

    struct WatchedWindowObstruction {
        enum Code: String {
            case covered
            case frontChanged = "front_changed"
        }

        let code: Code
        let detail: String
    }

    func watchedWindowMiss(_ step: MacHandStep, window number: Int, pid: Int32, context: MacOperationContext) -> WatchedWindowObstruction? {
        let windows = SystemMacVisualObstructionProbe.windows()
        switch step {
        case .mouse(let event):
            let hit = SystemMacVisualObstructionProbe.inputTop(in: windows, x: event.x, y: event.y)
            guard hit?.number != number else { return nil }
            let coveringWindow = hit.map { "\($0.ownerName)'s window \($0.number)" }
            return .init(code: .covered, detail: coveringWindow.map { "\($0) is at that point." } ?? "No window is at that point.")
        case .key(let event) where event.down:
            let focused = accessibilityActSource(context: context).focusedWindow(pid: pid, context: context)?.identity.frame
            let matches = focused.map { focused in windows.filter { window in
                window.ownerPID == pid && window.layer == 0
                    && abs(focused.x - window.frame.x) <= 2 && abs(focused.y - window.frame.y) <= 2
                    && abs(focused.w - window.frame.w) <= 2 && abs(focused.h - window.frame.h) <= 2
            } } ?? []
            guard matches.count == 1, matches[0].number == number else {
                return .init(code: .frontChanged, detail: "The watched window does not have keyboard focus.")
            }
            return nil
        case .key, .scroll, .wait: return nil
        }
    }
}
