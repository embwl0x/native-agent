import Foundation
import AppKit
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacControl+AppNavigation.swift` | Mac application and resolved URL navigation receipts |

extension MacControl {
    private func requestedAppName(_ body: [String: JSONValue]) throws -> String {
        let value = body["app"]?.stringValue
            ?? body["name"]?.stringValue
            ?? body["bundle_id"]?.stringValue
            ?? body["bundleId"]?.stringValue
            ?? ""
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MacControlError.missingField("app")
        }
        return trimmed
    }

    func handleFocusApp(_ body: [String: JSONValue], turn: Turn, context: MacOperationContext) async throws -> MacControlResult {
        if let rawPid = body["pid"]?.integerValue.flatMap(Int.init(exactly:)) {
            return try await handleFocusExact(pid: Int32(clamping: rawPid), body: body, turn: turn, context: context)
        }
        if let continuation = turn.macContinuation, continuation.isPending, body["background"] != .bool(true) {
            if let refusal = continuation.refusal(context: context) {
                return MacControlResult(ok: false, action: "focus_app",
                    output: .object(continuation.refusalOutput(refusal)), error: "continuation_unavailable",
                    durationMs: 0)
            }
            guard let app = continuation.app else {
                return MacControlResult(ok: false, action: "focus_app",
                    output: .object(["message": .string(continuation.modelContext(context: context))]), error: "continuation_unavailable",
                    durationMs: 0)
            }
            return try await handleFocusExact(pid: app.processIdentifier, body: body, turn: turn, context: context)
        }
        let app = try requestedAppName(body)
        let started = now()
        var output: [String: JSONValue]
        let failure: String?
        do {
            try Task.checkCancellation()
            if body["background"] == .bool(true) {
                let result = try await appControlAdapter.launchApp(named: app, context: context)
                return MacControlResult(
                    ok: true, action: "focus_app",
                    output: .object(appControlOutput(result, status: result.launched ? "launched" : "running", verified: false)),
                    error: nil, durationMs: Int(now().timeIntervalSince(started) * 1000)
                )
            }
            let result = try await appControlAdapter.focusApp(named: app, context: context)
            failure = nil
            output = appControlOutput(result, status: "focused", verified: true)
        } catch is CancellationError {
            throw CancellationError()
        } catch let late as OperationWaitBudget.Exceeded {
            throw late
        } catch {
            failure = error.localizedDescription
            output = [
                "requested": .string(app),
                "status": .string("failed"),
                "error": .string(error.localizedDescription),
            ]
            if let evidence = error as? ToolFailureError {
                output.merge(evidence.failureEvidence(defaultCode: "focus_failed")) { _, owned in owned }
            }
        }
        return MacControlResult(ok: failure == nil, action: "focus_app", output: .object(output),
            error: failure, durationMs: Int(now().timeIntervalSince(started) * 1000))
    }

    func handleFocusExact(pid: Int32, body: [String: JSONValue], turn: Turn, context: MacOperationContext) async throws -> MacControlResult {
        let started = now()
        func finish(_ status: String, _ extra: [String: JSONValue] = [:]) -> MacControlResult {
            let front = accessibilitySource(context: context).frontmostApp()?.processIdentifier == pid
            let ok = status == "focused" && front
            let reported = ok || status != "focused" ? status : "focus_unverified"
            var output: [String: JSONValue] = [
                "status": .string(reported),
                "pid": .int(Int64(pid)),
                "frontmost_pid_matches": .bool(front),
                "verified": .bool(ok),
            ]
            for (key, value) in extra { output[key] = value }
            return MacControlResult(
                ok: ok, action: "focus_app", output: .object(output),
                error: ok ? nil : reported,
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            )
        }
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return finish("app_gone")
        }
        if PersonOnlyWindows.isOwnProcess(pid) {
            guard context.driver?.allowsEmission(context: context) == true else { return finish("yielded_to_user") }
            do { return finish("focused", try await MacApplications.activate(app, context: context)) }
            catch is CancellationError { throw CancellationError() }
            catch { return finish("activation_unconfirmed", ["message": .string(error.localizedDescription)]) }
        }
        let exact = body["frame_id"]?.stringValue
        let continuation = turn.macContinuation.flatMap { $0.isPending ? $0 : nil }
        var identity = continuation?.window
        if continuation != nil {
            guard identity?.pid == pid else { return finish("continuation_target_mismatch") }
            if let exact {
                guard let recorded = await lookFrameStore.frame(frameId: exact, context: context)?.windowIdentity,
                      recorded.pid == pid, let native = recorded.nativeWindow, identity?.nativeWindow == native else {
                    return finish("continuation_target_mismatch")
                }
            }
        } else if let exact {
            identity = await lookFrameStore.frame(frameId: exact, context: context)?.windowIdentity
            guard let recorded = identity, recorded.pid == pid else { return finish("front_window_changed") }
        } else if case .object(let recorded)? = body["window"] {
            let frame = MacFourVerbs.frame(recorded["frame"])
            if case .string(let role)? = recorded["role"] {
                var subrole: String?
                if case .string(let value)? = recorded["subrole"] { subrole = value }
                identity = MacAXWindowIdentity(pid: pid, index: recorded["index"]?.integerValue.flatMap(Int.init(exactly:)), role: role, subrole: subrole,
                    title: recorded["title"]?.stringValue, frame: frame)
            }
        }
        let windows: [MacAXWindowRef]
        do { windows = try accessibilityActSource(context: context).windows(pid: pid, context: context) }
        catch {
            return finish("window_read_unavailable", ["message": .string(error.localizedDescription),
                "remedy": .string("Read this app again after repairing its Accessibility read; no window was selected or raised.")])
        }
        var chosen: MacAXWindowRef?
        var windowMatched = false
        if let identity,
           case .matched(let hit, _) = MacAXWindowIdentity.match(identity, among: windows.map { ($0, $0.identity) }) {
            chosen = hit
            windowMatched = true
        } else if identity != nil || exact != nil || continuation != nil || body["window"] != nil {
            return finish("front_window_changed")
        } else {
            chosen = windows.first
        }
        guard let chosen else {
            guard identity == nil, exact == nil else { return finish("app_has_no_window") }
            guard context.driver?.allowsEmission(context: context) == true else { return finish("yielded_to_user") }
            do {
                let notes = try await MacApplications.activate(app, context: context)
                return finish("focused", notes.merging(["window_matched": .bool(false)]) { _, new in new })
            }
            catch is CancellationError { throw CancellationError() }
            catch { return finish("activation_unconfirmed", ["message": .string(error.localizedDescription)]) }
        }
        if let continuation, let refusal = continuation.refusal(context: context) {
            return finish("continuation_unavailable", continuation.refusalOutput(refusal))
        }
        let held = await MacBodyNerve.holding(chosen.identity, turn: turn, context: context, expect: .activateOrRaise) {
            await accessibilityActSource(context: context).raise(chosen, context: context)
        }
        let outcome = held.value
        guard outcome == .performed else {
            var extra = outcome.receipt.merging(held.receipt) { _, new in new }
            extra["raise"] = .string(outcome.rawValue)
            if let why = accessibilityActSource(context: context).raiseDiagnostic { extra["diagnostic"] = .string(why) }
            return finish(outcome.status == .unverified ? "focus_unverified" : "focus_failed", extra)
        }
        guard let focused = accessibilityActSource(context: context).focusedWindow(pid: pid, context: context),
              case .matched = MacAXWindowIdentity.match(chosen.identity, among: [(focused, focused.identity)]) else {
            return finish("front_window_changed", outcome.receipt.merging(held.receipt) { _, new in new })
        }
        return finish("focused", [
            "window_matched": .bool(windowMatched),
            "focused_window_matches": .bool(true),
            "window_frame": chosen.identity.frame?.toJSON() ?? .null,
        ].merging(outcome.receipt) { _, new in new }.merging(held.receipt) { _, new in new })
    }

    func handleOpenTarget(_ body: [String: JSONValue], context: MacOperationContext) async throws -> MacControlResult {
        guard let raw = body["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              (scheme == "file" || scheme == "x-apple.systempreferences"
                || (["http", "https"].contains(scheme) && url.host != nil)) else {
            throw MacControlError.missingField("url")
        }
        let started = now()
        do {
            var output = try await openTargetAdapter.requestOpen(url, app: body["app"]?.stringValue, background: body["background"] == .bool(true), context: context)
            output["status"] = .string("requested")
            output["verified"] = .bool(false)
            return MacControlResult(ok: true, action: "open_target", output: .object(output),
                error: nil, durationMs: Int(now().timeIntervalSince(started) * 1000))
        } catch let late as OperationWaitBudget.Exceeded {
            throw late
        } catch let refusal as MacAppActRefusal {
            return refusal.result(action: "open_target")
        } catch let failure as ToolFailureError {
            return MacControlResult(ok: false, action: "open_target",
                output: .object(["status": .string(failure.status.rawValue), "timed_out": .bool(failure.status == .timeout), "verified": .bool(false),
                                 "effects": .string(failure.effects.rawValue), "message": .string(failure.message)]),
                error: failure.message, durationMs: Int(now().timeIntervalSince(started) * 1000))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return MacControlResult(ok: false, action: "open_target",
                output: .object(["status": .string("request_refused"), "verified": .bool(false)]),
                error: "Launch Services could not open \(raw): \(error.localizedDescription)",
                durationMs: Int(now().timeIntervalSince(started) * 1000))
        }
    }

    func handleQuitApp(_ body: [String: JSONValue], context: MacOperationContext) async throws -> MacControlResult {
        let app = try requestedAppName(body)
        let started = now()
        do {
            let result = try await appControlAdapter.quitApp(named: app, context: context)
            let ok = result.terminated || result.alreadyInDesiredState
            var output = appControlOutput(result, status: ok ? "quit_requested" : "quit_failed", verified: false)
            do {
                let observedRunning = try await appControlAdapter.isApplicationRunning(matching: result.bundleIdentifier ?? app, context: context)
                output["verified"] = .bool(ok && !observedRunning)
            } catch {
                output["verification"] = .string("unavailable")
                output["verification_error"] = .string(error.localizedDescription)
                output["remedy"] = .string("""
                    Inspect the app's current running state before requesting quit again; repair the reported app-index failure if inspection is unavailable.
                    """)
            }
            return MacControlResult(
                ok: ok,
                action: "quit_app",
                output: .object(output),
                error: ok ? nil : "quit_app failed for \(app)",
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let late as OperationWaitBudget.Exceeded {
            throw late
        } catch {
            return MacControlResult(
                ok: false,
                action: "quit_app",
                output: .object([
                    "requested": .string(app),
                    "status": .string("failed"),
                    "error": .string("\(error)"),
                ]),
                error: "\(error)",
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            )
        }
    }

    private func appControlOutput(
        _ result: AppControlRunResult,
        status: String,
        verified: Bool
    ) -> [String: JSONValue] {
        [
            "requested": .string(result.requestedName),
            "matched_name": result.matchedName.map { .string($0) } ?? .null,
            "bundle_identifier": result.bundleIdentifier.map { .string($0) } ?? .null,
            "process_identifier": result.processIdentifier.map { .int(Int64($0)) } ?? .null,
            "launched": .bool(result.launched),
            "activated": .bool(result.activated),
            "terminated": .bool(result.terminated),
            "already_in_desired_state": .bool(result.alreadyInDesiredState),
            "verified": .bool(verified),
            "status": .string(status),
        ].merging(result.observations) { _, new in new }
    }
}
