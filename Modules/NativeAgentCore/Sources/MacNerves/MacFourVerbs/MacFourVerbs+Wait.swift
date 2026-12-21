import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `MacFourVerbs+Wait.swift` | `MacFourVerbs.wait`: Required AX/app signals, bounded text rechecks and settling within one deadline, ended at once by cancellation, Stop, a hand-back or the person's own input, one deadline taken when the wait begins bounds every read, the signal pacing and acceptance: no read starts past it, a match or a settle counts only from a read begun and returned before it, and a change signalled before it is read before it; text matches only what the window itself shows, never words the reader writes; a mac.act step's until and a plain after hold the movement's one window, and awaited text containing the call's typed text is called the typed text |

extension MacFourVerbs {

    @concurrent public func wait(until: String? = nil, seconds: Double? = nil, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        await waited(until: until, seconds: seconds, turn: turn, context: context).reply
    }

    func waited(until: String?, seconds: Double?, app: String? = nil, pid: Int32? = nil, window: MacAXNativeElementIdentity? = nil,
                holdsWindow: Bool = false, typed: [String] = [], turn: Turn,
                context: MacOperationContext) async -> (reply: MacFourVerbsReply, last: Sighting?) {
        let budget = min(max(seconds ?? Self.defaultWaitSeconds, 0), Self.maxWaitSeconds)
        let needle = until?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let waitingForText = needle?.isEmpty == false
        let startedAt = clock.monotonicSeconds()
        let ends = ContinuousClock.now + .seconds(budget)
        let reading = context.with(\.deadline, context.deadline.map { min($0, ends) } ?? ends)
        func timeLeft() -> Double { reading.wallDate?.timeIntervalSinceNow ?? 0 }
        let stop = ChatCancelFlag.stop(on: turn)
        func halted() -> Bool {
            Task.isCancelled || ChatCancelFlag.isRaised(stop) || context.driver?.handedBack == true
                || context.driver?.yieldedToPerson == true || context.driver?.personInputSinceBound == true
        }
        let shown = Self.quoted(until ?? "", typed: typed)
        let lead = shown.prefix(1).uppercased() + String(shown.dropFirst())

        func elapsedNow() -> Double { clock.monotonicSeconds() - startedAt }
        func cancelled() -> MacFourVerbsReply {
            MacFourVerbsReply(ok: false, text: "Waiting was cancelled.", detail: ["outcome": .string("cancelled"), "status": .string("cancelled"),
                "error": .string("cancelled"), "effects": .string("unknown"),
                "remedy": Repair.terminal(instruction: "The wait was cancelled; no further observation runs for this request.")])
        }
        func observationUnavailable(_ detail: String) -> MacFourVerbsReply {
            MacFourVerbsReply(ok: false, text: detail + " Read this app again after repairing its Accessibility observation; no watch was started.",
                detail: ["outcome": .string("unavailable"), "error": .string("observation_unavailable"),
                    "message": .string(detail), "effects": .string("none"),
                    "remedy": Repair.reconcile(instruction: "Inspect the app's Accessibility access and read the app again before waiting.",
                        nextCall: .object(["tool": .string("app"), "input": .object(["page": .string("mac")])]))])
        }
        func refusal(_ reply: MacFourVerbsReply) async -> MacFourVerbsReply {
            guard reply.detail["status"] == .string("in_process_route") else { return reply }
            if !waitingForText, seconds != nil {
                let left = timeLeft()
                if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
                guard !halted() else { return cancelled() }
                return MacFourVerbsReply(ok: true,
                    text: "Waited \(Self.seconds(elapsedNow())) (NativeAgent is in front, so there was no other screen to watch).",
                    detail: ["outcome": .string("waited"), "seconds": .double(elapsedNow())])
            }
            return MacFourVerbsReply(
                ok: false,
                text: """
                    NativeAgent is in front, so wait cannot watch an external app. For a delay only, set seconds and omit until. Inspect NativeAgent with app \
                    {page:\"current\"}, or pass agent: name to wait for a contact's in-flight reply.
                    """,
                detail: reply.detail.merging([
                    "status": .string("refused"), "reason": .string("self_screen_wait_unavailable"),
                    "error": .string("self_screen_wait_unavailable"), "effects": .string("none"),
                    "remedy": Repair.reconcile(instruction: "Read NativeAgent's current page; screen waiting observes external apps.",
                        nextCall: .object(["tool": .string("app"), "input": .object(["page": .string("current")])])),
                ]) { _, new in new }
            )
        }
        guard !halted() else { return (cancelled(), nil) }

        func read(_ hit: Sighting, _ fields: [String: JSONValue]) -> [String: JSONValue] {
            fields.merging(hit.detail.filter { ["frame_id", "partial", "coverage"].contains($0.key) }) { current, _ in current }
        }
        func partial(_ hit: Sighting) -> Bool { hit.detail["partial"] == .bool(true) }
        func matched(_ hit: Sighting, _ elapsed: Double, already: Bool) -> MacFourVerbsReply {
            MacFourVerbsReply(
                ok: true,
                text: (already ? "\(lead) was on screen at the first read."
                    : "\(lead) appeared after \(Self.seconds(elapsed)).") + "\n" + hit.render,
                detail: read(hit, ["outcome": .string("matched"), "matched_first_read": .bool(already), "seconds": .double(elapsed)])
            )
        }
        func settled(_ hit: Sighting, _ elapsed: Double) -> MacFourVerbsReply {
            MacFourVerbsReply(
                ok: true,
                text: "Settled after \(Self.seconds(elapsed))"
                    + (partial(hit) ? ", within the part of the window that could be read" : "") + ".\n" + hit.render,
                detail: read(hit, ["outcome": .string("settled"), "seconds": .double(elapsed)])
            )
        }

        func elsewhere() -> MacFourVerbsReply {
            MacFourVerbsReply(ok: false, text: "The window this movement holds closed or another window of the app is selected, so \(shown) was not looked for there.",
                detail: ["outcome": .string("elsewhere"), "error": .string("window_changed")])
        }

        func timedOut(_ last: Sighting?) -> MacFourVerbsReply {
            let elapsed = elapsedNow()
            let ending = waitingForText
                ? "Timed out after \(Self.seconds(elapsed)) — \(shown) was not seen"
                    + (last.map(partial) == true ? " in the part of the window that could be read; the rest was not read, so it may be there." : ".")
                : "Timed out after \(Self.seconds(elapsed)) — I couldn't confirm that the screen settled."
            let fields: [String: JSONValue] = ["outcome": .string("timeout"), "seconds": .double(elapsed)]
            return MacFourVerbsReply(ok: false, text: ending + (last.map { "\n" + $0.render } ?? ""),
                detail: last.map { read($0, fields) } ?? fields)
        }

        func unread() -> MacFourVerbsReply {
            let elapsed = elapsedNow()
            return MacFourVerbsReply(ok: false, text: "Timed out after \(Self.seconds(elapsed)) — the window could not be read in that time.",
                detail: ["outcome": .string("unread"), "error": .string("window_unread"), "seconds": .double(elapsed)])
        }

        if reading.expired { return (unread(), nil) }
        let first: Sighting
        switch await sight(part: nil, app: app, pid: pid, turn: turn, context: reading) {
        case .blind(let reply):
            if reading.expired { return (unread(), nil) }
            return (await refusal(reply), nil)
        case .seen(let seen): first = seen
        }
        guard !halted() else { return (cancelled(), first) }
        let held = holdsWindow ? window ?? first.window?.nativeWindow : nil
        if holdsWindow, held == nil || first.window?.nativeWindow != held { return (elsewhere(), nil) }
        var last = first
        var previous = first.effectRender
        var lastRenderAt = clock.monotonicSeconds()
        var previousWindow = first.window?.nativeWindow
        if let needle, !needle.isEmpty, first.observedText.lowercased().contains(needle) {
            return (matched(first, elapsedNow(), already: true), first)
        }
        if reading.expired { return (timedOut(first), first) }

        var observedPID = first.pid
        var signals = MacWaitSignals(
            effects: effectObserverSource,
            activation: appActivationSource,
            pid: first.pid
        )
        defer { signals.stop() }
        if let failure = signals.installationFailure { return (observationUnavailable(failure), first) }

        while true {
            guard !halted() else { return (cancelled(), last) }
            let remaining = timeLeft()
            if remaining <= 0 { break }
            let slice = min(
                remaining,
                !waitingForText ? Self.settleQuietSeconds
                    : remaining > Self.lastReadSeconds ? min(Self.textRecheckSeconds, remaining - Self.lastReadSeconds) : remaining
            )
            let fired = await awaitSignal(
                signals,
                window: slice,
                notBefore: waitingForText
                    ? min(lastRenderAt + Self.settleQuietSeconds, clock.monotonicSeconds() + remaining - Self.lastReadSeconds)
                    : lastRenderAt + Self.settleQuietSeconds,
                halted: halted
            )
            guard !halted() else { return (cancelled(), last) }
            if !fired, signals.isObserving, !waitingForText, slice < Self.settleQuietSeconds { break }
            if reading.expired { break }
            switch await sight(part: nil, app: app, pid: pid, turn: turn, context: reading) {
            case .blind(let reply):
                if reading.expired { return (unread(), nil) }
                return (await refusal(reply), nil)
            case .seen(let seen): last = seen
            }
            guard !halted() else { return (cancelled(), last) }
            if holdsWindow, last.window?.nativeWindow != held { return (elsewhere(), nil) }
            lastRenderAt = clock.monotonicSeconds()
            let elapsed = elapsedNow()
            if let needle, !needle.isEmpty, last.observedText.lowercased().contains(needle) {
                return (matched(last, elapsed, already: false), last)
            }
            if reading.expired { break }
            let needsReconciliation = last.pid != observedPID
            if needsReconciliation {
                signals.stop()
                observedPID = last.pid
                signals = MacWaitSignals(effects: effectObserverSource, activation: appActivationSource, pid: last.pid)
                if let failure = signals.installationFailure { return (observationUnavailable(failure), last) }
            }
            let seenWindow = last.window?.nativeWindow
            let sameWindow = previousWindow == nil || seenWindow == nil || seenWindow == previousWindow
            if !waitingForText, !needsReconciliation, sameWindow, previous == last.effectRender {
                return (settled(last, elapsed), last)
            }
            previous = last.effectRender
            previousWindow = last.window?.nativeWindow
        }
        return (timedOut(last), last)
    }

    static func observedText(_ percept: MacLookPercept, supplement: MacFourVerbsSupplement?) -> String {
        var shown: [String?] = [MacPerceptionCompiler.displayText(percept.windowTitle, json: percept.windowTitleJSON),
                                percept.modal?.displayLabel, percept.focus?.displayLabel]
        shown += percept.landmarks.map { MacPerceptionCompiler.displayText($0.label, json: $0.labelJSON) }
        shown += percept.affordances.flatMap { affordance -> [String?] in
            [affordance.displayLabel, affordance.secret ? nil : MacPerceptionCompiler.displayText(affordance.value, json: affordance.valueJSON)]
        }
        shown += percept.readouts.map(\.displayText)
        if let supplement {
            shown += supplement.contents.flatMap(\.rows).flatMap { row -> [String?] in [row.label?.display] + row.detail.map(\.display) }
            shown += supplement.controls.map(\.label.display)
            shown += supplement.values.map(\.text.display)
        }
        return shown.compactMap { $0 }.joined(separator: "\n")
    }

    static func quoted(_ text: String, typed: [String]) -> String {
        let expected = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if typed.contains(where: {
            let sent = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !sent.isEmpty && expected.contains(sent)
        }) { return "the typed text" }
        if !MacScreenViewBuilder.isSecretField(role: "AXTextField", subrole: nil, label: nil, value: text),
           case .string(let safe) = MacScreenViewTextRedaction.redactedLegendString(text, valueChars: 80) {
            return String(reflecting: safe)
        }
        return "the withheld text"
    }

    private func awaitSignal(
        _ signals: MacWaitSignals,
        window: Double,
        notBefore: Double,
        halted: () -> Bool
    ) async -> Bool {
        let deadline = clock.monotonicSeconds() + window
        var fired = false
        while !fired, !halted() {
            let left = deadline - clock.monotonicSeconds()
            if left <= 0 { break }
            fired = await signals.waitForSignal(seconds: min(left, Self.haltCheckSeconds))
        }
        if fired, !halted() {
            await clock.sleep(seconds: max(0, min(notBefore, deadline) - clock.monotonicSeconds()))
        }
        return signals.consume() || fired
    }

    static let defaultWaitSeconds: Double = 10
    static let maxWaitSeconds: Double = 60
    package static let stepWaitSeconds: Double = 5
    package static let stepWaitLimitSeconds: Double = 15
    static let stepWaitReserveSeconds: Double = 5
    static let haltCheckSeconds: Double = 0.25
    static let lastReadSeconds: Double = 0.5
    static let settleQuietSeconds: Double = 0.5
    static let textRecheckSeconds: Double = 5.0

}
