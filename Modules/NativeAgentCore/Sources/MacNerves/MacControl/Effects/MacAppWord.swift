import CoreFoundation
import Dispatch
import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import SenseCore
import AppKit
import ApplicationServices

// Blueprint: | `MacAppWord.swift` | Event-paced effect settlement that ends at the first held condition, at patience or, where a quiet is given, at one last reading once the app has notified and gone quiet, counted from the start of the wait at the earliest, the quiet asked again at each reading; off-lane app admission and payload-free mac.settled receipts |

enum MacSettleEnd: Sendable {
    case held, quiet, patience, stopped
    case failed(Error)

    var isHeld: Bool {
        if case .held = self { return true }
        return false
    }

    var traceStatus: String {
        switch self {
        case .held: "held"
        case .quiet: "quiet"
        case .patience: "patience"
        case .stopped: "stopped"
        case .failed: "failed"
        }
    }
}
enum MacAppReply: String, Sendable { case answered, gone, unreachable, busy, stopped, running }

struct MacSettledRow: Sendable {
    let what: String
    let endedBy: String
    var firstNotificationMs: Int? = nil
    var passGapMs: Int? = nil
    var passes = 0
    var busyWaitMs: Int? = nil
}

func macSettled(_ row: MacSettledRow) {
    let at = Date()
    TurnTraceBus.fire(TurnTraceEvent(kind: "mac.settled", title: "Mac settlement", status: row.endedBy, payload: .object([
        "what": .string(row.what), "ended_by": .string(row.endedBy),
        "first_notification_ms": row.firstNotificationMs.map { .int(Int64($0)) } ?? .null,
        "pass_gap_ms": row.passGapMs.map { .int(Int64($0)) } ?? .null,
        "passes": .int(Int64(row.passes)),
        "busy_wait_ms": row.busyWaitMs.map { .int(Int64($0)) } ?? .null
    ]), createdAt: NativeTimestampFormat.plainZulu(at), ts: at, turnId: TurnTraceContext.turnId, turn: nil),
        on: TurnTraceContext.bus ?? .shared)
}

func macSettle(_ what: String, signals: MacWaitSignals, patience: Double, until: Set<String> = [], quiet: @autoclosure () -> Double? = nil,
               isolation: isolated (any Actor)? = #isolation, finish: (MacSettleEnd) throws -> Void = { _ in },
               judge: () async throws -> Bool) async -> MacSettleEnd {
    await macSettleLoop(what, signals: signals, patience: patience, until: until, quiet: quiet(), record: true, finish: finish, judge: judge)
}

private func macSettleLoop(_ what: String, signals: MacWaitSignals, patience: Double, until: Set<String>,
                           quiet: @autoclosure () -> Double? = nil, record: Bool, isolation: isolated (any Actor)? = #isolation,
                           finish: (MacSettleEnd) throws -> Void = { _ in },
                           judge: () async throws -> Bool) async -> MacSettleEnd {
    let start = Date()
    let deadline = start.addingTimeInterval(max(0, patience))
    var passes = 0
    var gap: Int?
    var heard: Date?
    var due = deadline
    var end = MacSettleEnd.stopped
    defer {
        if record {
            macSettled(MacSettledRow(what: what, endedBy: end.traceStatus,
                firstNotificationMs: signals.collector.first().map { max(0, Int($0.at.timeIntervalSince(signals.startedAt) * 1000)) },
                passGapMs: gap, passes: passes))
        }
    }
    func finishWait(_ verdict: MacSettleEnd) -> MacSettleEnd {
        do {
            try finish(verdict)
            return verdict
        } catch is CancellationError where Task.isCancelled {
            return .stopped
        } catch {
            return .failed(error)
        }
    }
    func reckoned() -> Date {
        guard let pause = quiet(), let last = heard else { return deadline }
        return min(deadline, max(last, start).addingTimeInterval(pause))
    }
    while !Task.isCancelled {
        let batch = signals.collector.drain()
        gap = batch.last.map { max(0, Int(Date().timeIntervalSince($0.at) * 1000)) }
        heard = batch.last?.at ?? heard
        due = reckoned()
        let isDue = Date() >= due
        if until.isEmpty || batch.contains(where: { until.contains($0.kind) }) || isDue {
            passes += 1
            do {
                let satisfied = try await judge()
                if Task.isCancelled { break }
                if satisfied { end = finishWait(.held); return end }
            } catch {
                if Task.isCancelled { break }
                end = .failed(error)
                return end
            }
        }
        if Task.isCancelled { break }
        due = reckoned()
        let remaining = due.timeIntervalSinceNow
        if remaining <= 0 {
            let hasGoneQuiet = due < deadline
            if hasGoneQuiet ? isDue && !signals.consume() : isDue || !signals.consume() {
                end = finishWait(hasGoneQuiet ? .quiet : .patience)
                return end
            }
            continue
        }
        _ = await signals.waitForSignal(seconds: remaining)
    }
    return end
}

private final class MacAppReplyState: Sendable {
    struct Value { var reply: MacAppReply?; var cause: String?; var stopped = false; var probes = 0 }
    let value = Mutex(Value())
}

@concurrent func macAppReply(pid: Int32, context: MacOperationContext,
                             onFailure: @escaping @Sendable (String) -> Void = { _ in }) async -> MacAppReply {
    if Task.isCancelled { return .stopped }
    if context.expired { return .busy }
    let start = Date()
    let deadline = min(context.wallDate ?? .distantFuture, context.readDeadline ?? .distantFuture, start.addingTimeInterval(10))
    guard deadline > start else { return .busy }
    let state = MacAppReplyState()
    let collector = MacAXEffectCollector()
    let signals = MacWaitSignals(collector: collector)
    let launching = DispatchSemaphore(value: 0)
    defer { signals.stop(); state.value.withLock { $0.stopped = true }; launching.signal() }
    let center = NSWorkspace.shared.notificationCenter
    let termination = center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) { note in
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.pid == pid else { return }
        state.value.withLock { if !$0.stopped, $0.reply == nil { $0.reply = .gone } }
        collector.signal()
        launching.signal()
    }
    defer { center.removeObserver(termination) }
    guard !PersonOnlyWindows.isOwnProcess(pid) else { return .unreachable }
    DispatchQueue.global(qos: .userInitiated).async {
        func finish(_ reply: MacAppReply, cause: String? = nil) {
            state.value.withLock {
                if !$0.stopped, $0.reply == nil { $0.reply = reply; $0.cause = cause }
            }
            collector.signal()
        }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { finish(.gone); return }
        let element = AXUIElementCreateApplication(pid)
        var pause = 0.05
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        while !state.value.withLock({ $0.stopped || $0.reply != nil }) {
            if app.isTerminated { finish(.gone); return }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { finish(.busy); return }
            let configured = AXUIElementSetMessagingTimeout(element, Float(min(6, remaining)))
            guard configured == .success else { finish(.unreachable, cause: "AX message limit: \(configured.rawValue)"); return }
            state.value.withLock { $0.probes += 1 }
            let asked = Date()
            var value: CFTypeRef?
            let error = unsafe AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
            if error == .success, value != nil { finish(.answered); return }
            guard error == .cannotComplete else {
                finish(.unreachable, cause: "AX application role read: \(error.rawValue) (value present: \(value != nil))"); return
            }
            if Date().timeIntervalSince(asked) >= 1 { continue }
            let young = app.launchDate.map { $0.addingTimeInterval(10) } ?? (app.isFinishedLaunching ? .distantPast : deadline)
            guard Date() < young else {
                finish(.unreachable, cause: "The app returned AX cannot-complete (\(error.rawValue)) without a slow IPC wait, past its first 10 seconds."); return
            }
            let left = max(0, deadline.timeIntervalSinceNow)
            if observation == nil, !app.isFinishedLaunching {
                observation = app.observe(\.isFinishedLaunching, options: [.initial, .new]) { app, _ in
                    if app.isFinishedLaunching { launching.signal() }
                }
            }
            _ = launching.wait(timeout: .now() + min(pause, left))
            pause = min(pause * 2, 0.5)
        }
    }
    let seconds = max(0, deadline.timeIntervalSinceNow)
    let end = await macSettleLoop("app_reply", signals: signals, patience: seconds, until: [], record: false) { state.value.withLock { $0.reply != nil } }
    let reply: MacAppReply = state.value.withLock {
        $0.stopped = true
        switch end {
        case .stopped: return .stopped
        case .patience: return .busy
        default: return $0.reply ?? .busy
        }
    }
    if let cause = state.value.withLock({ $0.cause }) { onFailure(cause) }
    macSettled(MacSettledRow(what: "app_reply", endedBy: reply.rawValue, passes: state.value.withLock { $0.probes },
        busyWaitMs: max(0, Int(Date().timeIntervalSince(start) * 1000))))
    return reply
}

@concurrent func macAdmit(pid: Int32, context: MacOperationContext,
                          onFailure: @escaping @Sendable (String) -> Void = { _ in }) async -> MacAppReply {
    let reply = await macAppReply(pid: pid, context: context, onFailure: onFailure)
    guard reply == .answered, !Task.isCancelled, !context.expired else {
        return Task.isCancelled ? .stopped : reply == .answered ? .busy : reply
    }
    do { try await SystemMacAXElementSource.prepareRenderer(pid: pid, context: context.with(\.readDeadline, nil)) }
    catch {
        if Task.isCancelled { return .stopped }
        onFailure("Renderer admission: " + error.localizedDescription)
        let reply: MacAppReply = (try? macProcessStart(pid)) == nil ? .unreachable : .running
        macSettled(MacSettledRow(what: "renderer_admission", endedBy: reply.rawValue))
        return reply
    }
    return Task.isCancelled ? .stopped : context.expired ? .busy : .answered
}

extension MacControl {
    func macAdmissionRefusal(pid: Int32, action: String, reading: Bool, context: MacOperationContext) async -> MacControlResult? {
        if PersonOnlyWindows.isOwnProcess(pid) {
            return injectionRefusal(action: action, error: Self.selfInspectionError, status: 409)
        }
        let failure = MacAppReplyState()
        let reply = await macAdmit(pid: pid, context: context) { cause in failure.value.withLock { $0.cause = cause } }
        guard reply != .answered else { return nil }
        var message: String
        switch reply {
        case .busy: message = reading
            ? "The app did not answer accessibility before the deadline. Wait for it to answer before reading again."
            : "The app did not answer accessibility before the deadline. Wait for it to answer before another action."
        case .gone: message = "The app exited before answering."
        case .stopped: message = "Stopped while waiting for the app to answer."
        case .unreachable: message = "The app's accessibility channel could not answer. Inspect its accessibility availability."
        case .running: message = "The app is running but its window content is not ready yet. Look again before continuing."
        case .answered: return nil
        }
        if !reading { message += " Nothing was pressed." }
        var evidence: [String: JSONValue] = ["message": .string(message), "effects": .string("none"), "posted_events": .int(0)]
        if let cause = failure.value.withLock({ $0.cause }) {
            evidence["cause"] = .string(cause)
            evidence["message"] = .string(message + " " + cause)
        }
        return injectionRefusal(action: action, error: "app_" + reply.rawValue, status: 409, extra: evidence)
    }
}
