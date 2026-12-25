import ApplicationServices
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `MacControl+Dock.swift` | `MacControl`: `handleDocked`: an item of the Dock pressed as itself, or its menu opened, through accessibility; the live item is found at the press, and what it brought is read from the screen |

extension MacControl {
    func handleDocked(_ shown: MacImageCapture.Docked, action: String, turn: Turn, context: MacOperationContext) async -> MacControlResult {
        let started = now()
        func refused(_ error: String, _ guidance: String) -> MacControlResult {
            injectionRefusal(action: "ax_act", error: error, status: 409, extra: ["guidance": .string(guidance), "effects": .string("none")])
        }
        let item: MacDockItems.Item
        do { item = try MacDockItems.now(shown, context: context) } catch { return refused(error.code, error.reason) }
        guard let source = accessibilityActSource(context: context) as? SystemMacAXActSource,
              let target = source.target(item, context: context) else {
            return refused("ax_evidence_unavailable", "\"\(shown.title)\" in the Dock could not be read; look again.")
        }
        let before = MacChromeAnswer.read()
        let signals = MacWaitSignals(effects: effectObserverSource, activation: defaultMacAppActivationObserverSource(), pid: before.front)
        defer { signals.stop() }
        var answer: String?
        let held = await MacBodyNerve.holding(bundleURL: item.shown.url.flatMap(URL.init(string:)), turn: turn, context: context, expect: .hidInput) {
            () async -> MacAccessibilityActuator.ActResult? in
            guard context.driver?.allowsForeground(context: context) == true else { return nil }
            let result = MacAccessibilityActuator.act(source: source, target: target, action: action, value: nil, turn: turn, context: context)
            guard result.ok else { return result }
            context.sentInput?.record(action == kAXShowMenuAction ? "right_click" : "click", at: "\"\(shown.title)\" in the Dock")
            _ = await macSettle("dock_answer", signals: signals, patience: 3) {
                guard !Task.isCancelled else { return true }
                let opened = MacDockItems.opened(from: item, context: context)
                answer = opened.isEmpty ? before.change(to: .read()) : "It opened: " + opened.joined(separator: " · ") + "."
                return answer != nil
            }
            return result
        }
        await screenViewStore.invalidate()
        guard let result = held.value else {
            return refused(MacAttentionSessionStore.driverRefusal(context: context), "Nothing in the Dock was pressed.")
        }
        let verdict = MacActClosedLoop.ActClassification(
            status: !result.ok ? "failed" : answer == nil ? "acted_unobserved" : "acted",
            reason: result.ok && answer == nil ? "dock_unanswered" : nil,
            note: !result.ok ? nil : answer
                ?? "Nothing on the screen changed within 3 seconds; an app that was not running may still be opening.")
        var output: [String: JSONValue] = [
            "ok": .bool(result.ok),
            "method": .string(result.method),
            "requested_action": .string(result.requestedAction),
            "outcome": .string(result.outcome.rawValue),
            "dock_item": .string(shown.title),
        ]
        if !result.ok { output["guidance"] = result.outcome.cause.map(JSONValue.string) }
        return MacControlResult(
            ok: result.ok,
            action: "ax_act",
            output: .object(output.merging(verdict.receipt) { _, new in new }.merging(held.receipt) { _, new in new }
                .merging(result.outcome.receipt) { _, new in new }),
            error: result.error,
            durationMs: Int(now().timeIntervalSince(started) * 1000)
        )
    }
}
