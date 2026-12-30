import AppKit
import CoreGraphics
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacFourVerbs+Seat.swift` | `MacFourVerbs`, `SeatExpectation`, `actOnApp`: an act on an app reads its window, takes that window's seat, acts and leaves it once; an act bound to the window a look read runs in that window or not at all; an act whose app is not open opens it behind through go's application opening and acts on the verified landing; front:true brings the app forward for the user first and leaves it there; `settlementDispatch` |

extension MacFourVerbs {
    typealias SeatExpectation = (pid: Int32, frame: MacAXFrame?)

    func settlementDispatch(action: String, body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacControlResult? {
        let driver = context.driver?.settlementBinding()
        return await settle {
            await context.settling().holding(\.driver, driver) { context -> MacControlResult? in
                do { return try await host.dispatch(action: action, body: body, turn: turn, context: context) }
                catch {
                    return MacControlResult(ok: false, action: action,
                        output: .object(["status": .string("settlement_failed"),
                                         "message": .string(error.localizedDescription)]),
                        error: error.localizedDescription, durationMs: 0)
                }
            }
        }
    }

    func seated(pid: Int32, window: MacAXWindowIdentity? = nil, named: Bool, looking: Bool, turn: Turn, context: MacOperationContext,
                act: (MacOperationContext) async -> MacFourVerbsReply) async -> MacFourVerbsReply {
        if context.seat != nil { return await act(context) }
        do {
            let (reply, undrawn) = try await MacSeat.holding(pid: pid, window: window?.nativeWindow, named: named, looking: looking, turn: turn, context: context, act)
            guard let undrawn else { return reply }
            return .init(ok: reply.ok, text: reply.text + "\n" + undrawn, detail: reply.detail)
        } catch let refusal as MacAppActRefusal { return .init(ok: false, text: refusal.message, detail: refusal.fields) }
        catch let taken as MacWindowHolder.Taken {
            return .init(ok: false, text: taken.localizedDescription, detail: ["error": .string("window_in_use"), "effects": .string("none")])
        }
        catch {
            return .init(ok: false, text: error.localizedDescription,
                         detail: ["error": .string("window_out_of_reach"), "effects": .string("none")])
        }
    }

    func actOnApp(
        _ app: String,
        window: String? = nil,
        seek: String,
        needsWindow: Bool,
        front: Bool,
        looking: Bool,
        open: (() async -> AppOpening)?,
        turn: Turn, context: MacOperationContext, run: (SeatExpectation, Sighting?, MacOperationContext) async -> MacFourVerbsReply) async -> MacFourVerbsReply {
        let observed: Sighted
        if window == nil, let held = await turn.macActSight?.take(app: app, expectedPid: nil, turn: turn, context: context) {
            observed = .seen(held)
        } else {
            let capture = MacSightCaptureBinding(frameID: UUID().uuidString)
            observed = await sight(part: nil, app: app, window: window, seek: seek, observed: capture, turn: turn, context: context)
        }
        if let bound = context.actWindow {
            switch observed {
            case .blind(let reply): return bound.closed(context: context) == true ? Self.sightedWindowClosed("", screen: "") : reply
            case .seen(let hit): if let moved = Self.outsideSightedWindow(bound, hit, target: "", context: context) { return moved }
            }
        }
        let anchored: Sighting?
        switch observed {
        case .blind(let reply):
            if reply.detail["error"] == .string("app_not_running"), let open {
                let opening = await open()
                guard let landed = opening.landed else {
                    guard opening.reply.ok else { return opening.reply }
                    return MacFourVerbsReply(ok: false,
                        text: opening.reply.text + "\nThe act did not run: I could not confirm the app I opened is the one running.",
                        detail: opening.reply.detail.merging(["error": .string("open_unverified")]) { current, _ in current })
                }
                let acted = await actOnApp(landed.bundle, window: window, seek: seek, needsWindow: needsWindow, front: front, looking: looking,
                    open: nil, turn: turn, context: context, run: run)
                guard landed.launched else { return acted }
                let name = Self.string(opening.reply.detail["matched_name"]) ?? app
                return MacFourVerbsReply(ok: acted.ok, text: acted.text, detail: acted.detail.merging(["opened_first": .string(name)]) { $1 })
                    .led(by: "Opened \(name) first.")
            }
            guard !needsWindow, window == nil, Self.windowlessApp(reply.detail) || reply.detail["error"] == .string("window_minimized") else { return reply }
            anchored = nil
        case .seen(let hit): anchored = hit
        }
        let name = anchored?.appName ?? app
        guard let pid = anchored?.pid ?? Self.runningPID(app) else {
            return MacFourVerbsReply(ok: false, text: "I can't tell which process \(name) is, so nothing was sent.",
                detail: ["error": .string("app_unidentified"), "effects": .string("none")])
        }
        var expect: SeatExpectation = (pid, anchored?.windowFrame)
        var forward: [String: JSONValue] = [:]
        if front {
            var body: [String: JSONValue] = ["pid": .int(Int64(pid))]
            body["frame_id"] = anchored.map { .string($0.frameId) }
            switch await broughtForward(name, window: anchored?.window, body: body, turn: turn, context: context) {
            case .failure(let refusal): return refusal.reply
            case .success(let raised):
                expect.frame = raised.frame ?? expect.frame
                forward = raised.receipt
            }
        }
        var context = context
        if window != nil {
            guard let selected = anchored?.window, selected.nativeWindow != nil else {
                return .init(ok: false, text: "I couldn't identify that window. Nothing was sent.",
                    detail: ["error": .string("window_evidence_unavailable"), "effects": .string("none")])
            }
            context.actWindow = selected
        }
        let target = expect
        let reply = await seated(pid: pid, window: anchored?.window, named: true, looking: looking, turn: turn, context: context) { context in
            if let slid = context.seat?.slid { return await run((pid, slid), nil, context) }
            return await run(target, front ? nil : anchored, context)
        }
        return .init(ok: reply.ok, text: reply.text, detail: reply.detail.merging(forward) { _, new in new })
    }

    struct NotForward: Error { let reply: MacFourVerbsReply }

    func broughtForward(_ name: String, window: MacAXWindowIdentity?, body: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> Result<(frame: MacAXFrame?, receipt: [String: JSONValue]), NotForward> {
        do { if let number = window?.nativeWindow.flatMap(MacSeat.number) { try turn.macWindows?.check(number) } }
        catch {
            return .failure(.init(reply: .init(ok: false, text: error.localizedDescription, detail: ["error": .string("window_in_use"), "effects": .string("none")])))
        }
        let front = NSWorkspace.shared.frontmostApplication?.pid
        let raised: MacControlResult
        do { raised = try await host.dispatch(action: "focus_app", body: body, turn: turn, context: context) }
        catch { return .failure(.init(reply: Self.unknownActionReply(error, operation: "bringing \(name) forward", app: name))) }
        let output = Self.object(raised.output)
        guard !raised.ok else {
            return .success((Self.frame(output["window_frame"]), ["brought_forward": .string(name),
                "owner_front_changed": .bool(front != NSWorkspace.shared.frontmostApplication?.pid)]))
        }
        var detail = Self.operationDetail(raised)
        let code = raised.error ?? "front_raise_failed"
        detail["error"] = .string(code)
        if code.hasPrefix("human_takeover:") { return .failure(.init(reply: .init(ok: false, text: code, detail: detail))) }
        if code == MacControl.personActive {
            let touched = output["effects"] != .string("none")
            detail["effects"] = .string(touched ? "unknown" : "none")
            detail["effects_may_have_occurred"] = .bool(touched)
            return .failure(.init(reply: .init(ok: false, text: Self.string(output["guidance"]) ?? code, detail: detail)))
        }
        detail["raise_diagnostic"] = output["diagnostic"]
        return .failure(.init(reply: .init(ok: false, text: code == "front_window_changed"
            ? "The \(name) window I looked at isn't there to bring forward any more (front_window_changed). I haven't acted."
            : "I couldn't bring \(name) forward (\(code)). I haven't acted.", detail: detail)))
    }

    static func runningPID(_ app: String) -> Int32? {
        guard case .matched(let running) = MacBackgroundSight.resolve(app, among: SystemMacAXElementSource().runningApps()) else { return nil }
        return running.processIdentifier
    }
}
