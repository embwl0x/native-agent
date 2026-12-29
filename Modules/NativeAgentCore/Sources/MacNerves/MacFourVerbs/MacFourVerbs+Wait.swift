import AppKit
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `MacFourVerbs+Wait.swift` | One cancellable window wait for mac.wait, step until and plain after. Subscribe before reading, reconcile a new process and report the last read started within the caller's deadline. |

extension MacFourVerbs {

    @concurrent public func wait(until: String? = nil, seconds: Double? = nil, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        await waited(until: until, seconds: seconds, turn: turn, context: context).reply
    }

    private typealias WaitResult = (reply: MacFourVerbsReply, last: Sighting?)

    private static var cancelledWait: WaitResult {
        (.init(ok: false, text: "I stopped waiting.", detail: ["outcome": .string("cancelled"), "status": .string("cancelled"),
            "error": .string("cancelled"), "effects": .string("unknown"),
            "remedy": Repair.terminal(instruction: "The wait was cancelled.")]), nil)
    }

    func waited(until: String?, seconds: Double?, app: String? = nil, pid: Int32? = nil, window: MacAXNativeElementIdentity? = nil,
                holdsWindow: Bool = false, typed: [String] = [], opening: MacWaitSignals? = nil, turn: Turn,
                context: MacOperationContext) async -> (reply: MacFourVerbsReply, last: Sighting?) {
        guard !Task.isCancelled else { return Self.cancelledWait }
        let asked = seconds ?? Self.defaultWaitSeconds
        let budget = asked.isFinite ? min(max(asked, 0), Self.maxWaitSeconds) : 0
        let startedAt = clock.monotonicSeconds()
        let ends = ContinuousClock.now + .seconds(budget)
        let deadline = min(context.deadline ?? ends, ends)
        let driver: MacDriverBinding
        if let bound = context.driver { driver = bound }
        else if context.observationMode == .passive { driver = MacAttentionSessionStore.shared.passiveBinding() }
        else {
            do { driver = try await MacAttentionSessionStore.shared.bindDriver() }
            catch {
                let failure = SenseFailure(error)
                return (.init(ok: false, text: failure.message, detail: ["error": .string(failure.code),
                    "effects": .string("none"), "remedy": failure.remedy ?? .null]), nil)
            }
        }
        defer { if context.driver == nil { driver.cancel() } }
        let reading = context.with(\.deadline, deadline).with(\.driver, driver)
        let stop = ChatCancelFlag.stop(on: turn)
        let (events, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let notices = stop.map { _ in
            ObservationNotifications(names: [ChatCancelFlag.Interruption.name]) { wake.yield(()) }
        }
        let files = stop.map {
            FileChangeWatcher(paths: ChatCancelFlag.watchedPaths($0), onFailure: { _ in wake.finish() }) { _ in wake.yield(()) }
        }
        defer { notices?.cancel(); files?.cancel(); wake.finish() }
        func interruption() -> WaitResult? {
            if Task.isCancelled || driver.waitInterrupted || (stop != nil && ChatCancelFlag.isRestarting) || ChatCancelFlag.isRaised(stop) {
                return Self.cancelledWait
            }
            guard files?.isArmed == false else { return nil }
            return (.init(ok: false, text: "I couldn't watch for Stop.", detail: ["outcome": .string("unavailable"),
                "error": .string("stop_observation_unavailable"), "effects": .string("none")]), nil)
        }
        let changes = await driver.driverChanges()
        if let stopped = interruption() { return stopped }
        let result = await withTaskGroup(of: WaitResult.self) { group in
            group.addTask {
                for await _ in changes where driver.waitInterrupted { break }
                return Self.cancelledWait
            }
            if let stop {
                group.addTask {
                    for await _ in events where ChatCancelFlag.isRestarting || ChatCancelFlag.isRaised(stop) { break }
                    return Self.cancelledWait
                }
            }
            group.addTask {
                await self.watchWindow(until: until, delay: seconds != nil, app: app, pid: pid, window: window, holdsWindow: holdsWindow,
                    typed: typed, opening: opening, startedAt: startedAt, turn: turn, reading: reading)
            }
            let first = await group.next()
            group.cancelAll()
            return first ?? Self.cancelledWait
        }
        return interruption() ?? result
    }

    private enum WindowRead: String {
        case first, change, rebound, recheck, deadline, quiet
    }

    private struct WaitAnswer {
        let reading: MacOperationContext
        let delay: Bool
        let waitingForText: Bool
        let shown: String
        let clock: SystemMacFourVerbsClock
        let startedAt: Double

        func timeLeft() -> Double { reading.wallDate?.timeIntervalSinceNow ?? 0 }
        func halted() -> Bool { Task.isCancelled || reading.driver?.waitInterrupted == true }
        func elapsedNow() -> Double { clock.monotonicSeconds() - startedAt }

        func observationUnavailable(_ detail: String) -> MacFourVerbsReply {
            MacFourVerbsReply(ok: false, text: detail,
                detail: ["outcome": .string("unavailable"), "error": .string("observation_unavailable"),
                    "message": .string(detail), "effects": .string("none"),
                    "remedy": Repair.reconcile(instruction: "Inspect the app's Accessibility access and read the app again before waiting.",
                        nextCall: .object(["tool": .string("app"), "input": .object(["page": .string("mac")])]))])
        }
        func refusal(_ reply: MacFourVerbsReply) async -> MacFourVerbsReply {
            guard reply.detail["status"] == .string("in_process_route") else { return reply }
            if !waitingForText, delay {
                let left = timeLeft()
                if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
                guard !halted() else { return MacFourVerbs.cancelledWait.reply }
                return MacFourVerbsReply(ok: true,
                    text: "Waited \(MacFourVerbs.seconds(elapsedNow())) (NativeAgent is in front, so there was no other screen to watch).",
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

        func read(_ hit: Sighting, _ fields: [String: JSONValue]) -> [String: JSONValue] {
            fields.merging(hit.detail.filter { ["frame_id", "partial", "coverage"].contains($0.key) }) { current, _ in current }
        }
        func partial(_ hit: Sighting) -> Bool { hit.detail["partial"] == .bool(true) }
        func matched(_ hit: Sighting, _ elapsed: Double, source: WindowRead, first: Bool) -> MacFourVerbsReply {
            let when = switch source {
            case .first: "first read"
            case .change: "signal"
            case .rebound: "reread"
            case .recheck: "recheck"
            case .deadline: "final read"
            case .quiet: "quiet"
            }
            return MacFourVerbsReply(ok: true, text: "I saw \(shown) (\(when)).\n" + hit.render,
                detail: read(hit, ["outcome": .string("matched"), "matched_first_read": .bool(first), "seconds": .double(elapsed)]))
        }
        func settled(_ hit: Sighting, _ elapsed: Double) -> MacFourVerbsReply {
            let scope = partial(hit) ? "Readable part" : "View"
            return MacFourVerbsReply(ok: true, text: "\(scope) unchanged.\n" + hit.render,
                detail: read(hit, ["outcome": .string("settled"), "seconds": .double(elapsed)]))
        }

        func elsewhere() -> MacFourVerbsReply {
            MacFourVerbsReply(ok: false, text: "The window this movement holds closed or another window of the app is selected, so \(shown) was not looked for there.",
                detail: ["outcome": .string("elsewhere"), "error": .string("window_changed")])
        }

        func timedOut(_ last: Sighting) -> MacFourVerbsReply {
            let elapsed = elapsedNow()
            let ending = waitingForText
                ? "I didn't see \(shown)" + (partial(last) ? " in the part I could read." : ".")
                : "I couldn't confirm the view held still."
            let fields: [String: JSONValue] = ["outcome": .string("timeout"), "seconds": .double(elapsed)]
            return MacFourVerbsReply(ok: false, text: "Timed out after \(MacFourVerbs.seconds(elapsed)). \(ending)\n" + last.render,
                detail: read(last, fields))
        }

        func unread() -> MacFourVerbsReply {
            let elapsed = elapsedNow()
            return MacFourVerbsReply(ok: false, text: "Timed out after \(MacFourVerbs.seconds(elapsed)) — the window could not be read in that time.",
                detail: ["outcome": .string("unread"), "error": .string("window_unread"), "seconds": .double(elapsed)])
        }
    }

    private func watchWindow(until: String?, delay: Bool, app: String?, pid: Int32?, window: MacAXNativeElementIdentity?,
                             holdsWindow: Bool, typed: [String], opening: MacWaitSignals?, startedAt: Double,
                             turn: Turn, reading: MacOperationContext) async -> WaitResult {
        let needle = until?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let waitingForText = needle?.isEmpty == false
        let answer = WaitAnswer(reading: reading, delay: delay, waitingForText: waitingForText,
            shown: Self.quoted(until ?? "", typed: typed), clock: clock, startedAt: startedAt)
        guard !answer.halted() else { return Self.cancelledWait }
        guard !reading.expired else { return (answer.unread(), nil) }
        var observedPID = pid ?? reading.seat?.pid
        if observedPID == nil, app == nil, let front = MacKeyFront.app()?.pid, front > 0, !PersonOnlyWindows.isOwnProcess(front) {
            observedPID = front
        }
        func subscribe(_ process: Int32) -> MacWaitSignals {
            MacWaitSignals(effects: effectObserverSource, activation: appActivationSource, pid: process)
        }
        guard !reading.expired, !answer.halted() else { return (answer.unread(), nil) }
        var signals = opening ?? observedPID.map(subscribe)
        defer { signals?.stop() }
        var held = window
        var last: Sighting?
        var source = WindowRead.first
        var finalCheck = false
        var passes = 0
        var end = "unread"
        defer { macSettled(.init(what: "window_wait", endedBy: answer.halted() ? "stopped" : end, passes: passes)) }
        while !reading.expired {
            guard !answer.halted() else { return Self.cancelledWait }
            if let failure = signals?.installationFailure {
                end = "unavailable"
                return (answer.observationUnavailable(failure), nil)
            }
            let began = clock.monotonicSeconds()
            if opening != nil, held == nil, let pid { held = MacWindowSurface.listed(pid, reading)?.first }
            if opening == nil || held != nil {
                guard !reading.expired, !answer.halted() else { return (answer.unread(), nil) }
                passes += 1
                let result = await sight(part: nil, app: app, pid: pid, turn: turn, context: reading)
                guard !answer.halted() else { return Self.cancelledWait }
                if reading.expired, case .blind = result { return (answer.unread(), nil) }
                let seen: Sighting
                switch result {
                case .blind(let reply):
                    let refused = await answer.refusal(reply)
                    end = Self.string(refused.detail["outcome"]) ?? "blind"
                    return (refused, nil)
                case .seen(let hit): seen = hit
                }
                if holdsWindow {
                    held = held ?? seen.window?.nativeWindow
                    guard held != nil, seen.window?.nativeWindow == held, pid == nil || pid == seen.pid else {
                        end = "elsewhere"
                        return (answer.elsewhere(), nil)
                    }
                }
                guard let process = seen.pid, process > 0 else {
                    end = "unavailable"
                    return (answer.observationUnavailable("I couldn't identify the app to watch."), nil)
                }
                if process != observedPID {
                    signals?.stop()
                    observedPID = process
                    signals = subscribe(process)
                    source = .rebound
                    last = nil
                    finalCheck = false
                    continue
                }
                if let needle, !needle.isEmpty, seen.observedText.lowercased().contains(needle) {
                    end = source.rawValue
                    return (answer.matched(seen, answer.elapsedNow(), source: source, first: passes == 1), seen)
                }
                let previous = last
                last = seen
                if signals?.consume() == true {
                    source = .change
                    continue
                }
                if !waitingForText, source == .quiet, Self.saw(before: previous, after: seen) == .unchanged {
                    end = source.rawValue
                    return (answer.settled(seen, answer.elapsedNow()), seen)
                }
            }
            guard let signals else { return (answer.unread(), nil) }
            let remaining = answer.timeLeft()
            guard remaining > 0 else { break }
            let pause: Double
            if finalCheck {
                pause = remaining
            } else {
                let cost = clock.monotonicSeconds() - began
                let reserve = min(Self.textRecheckSeconds, max(0.025, 1.5 * cost))
                let latest = max(0, remaining - reserve)
                pause = min(waitingForText ? Self.textRecheckSeconds : MacThingWatch.quiet, latest)
                source = pause == latest ? .deadline : (waitingForText ? .recheck : .quiet)
            }
            if pause == 0 {
                finalCheck = true
            } else if await signals.waitForSignal(seconds: pause) {
                source = .change
            } else if pause == remaining {
                break
            } else if source == .deadline {
                finalCheck = true
            }
        }
        guard !answer.halted() else { return Self.cancelledWait }
        guard let last else { return (answer.unread(), nil) }
        end = "timeout"
        return (answer.timedOut(last), last)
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

    static let defaultWaitSeconds: Double = 10
    static let maxWaitSeconds: Double = 60
    package static let stepWaitSeconds: Double = 5
    package static let stepWaitLimitSeconds: Double = 15
    static let stepWaitReserveSeconds: Double = 5
    static let textRecheckSeconds = 2.0
}
