import Foundation
import NativeAgentCore
import SenseCore
import CoreGraphics
import CoreMedia
import PersistenceCore
import ScreenCaptureKit
import Synchronization
import NativeAgentShared
// Blueprint: | `MacScreenWatch+Hands.swift` | `MacScreenWatch.hand`: Watch-owned input through the watched window's seat, held from its first hand until the watch ends; per-event authority, exact-window and secret drag checks |

extension MacScreenWatch {
    public func hand(_ verb: String, _ args: [String: JSONValue], context: MacOperationContext) async throws -> JSONValue {
        if let refusal = handRefusal { throw SenseFailure(code: refusal.code, message: refusal.message, remedy: refusal.fields["remedy"]) }
        guard admitOperation() else { throw over ?? CancellationError() }
        defer { finishOperation() }
        guard let verbs, let binding else {
            throw SenseFailure(code: "undeclared", message: "Declare reach hands to use hand.\(verb).")
        }
        if let over { throw over }
        guard await allowed() else { throw over ?? SenseFailure(code: "watch_ended", message: "Screen control was turned off.") }
        let window = try liveWindow()
        let geometry = MacScreenViewGeometry(bounds: place(window), pixelWidth: width, pixelHeight: height)
        func point(_ x: String, _ y: String) throws -> MacPointerPosition {
            guard let px = args[x].flatMap(\.finiteDoubleValue), let py = args[y].flatMap(\.finiteDoubleValue),
                  let point = geometry.screenPoint(imageX: px, imageY: py) else {
                throw SenseFailure(code: "point_outside_frame", message: """
                    hand.\(verb) takes \(x), \(y) inside the \(width)×\(height) frame; nothing was sent.
                    """)
            }
            return point
        }
        let four = try await verbs()
        try Task.checkCancellation()
        guard state.withLock({ $0.ended == nil }) else { throw over ?? CancellationError() }
        let reply: MacFourVerbsReply
        var landed: JSONValue = .null
        switch verb {
        case "click", "double_click", "right_click", "move", "drag":
            let at = try point("x", "y"), to = verb == "drag" ? try point("to_x", "to_y") : nil
            let secrets = state.withLock { $0.secrets }
            if to != nil, secrets == nil {
                throw SenseFailure(code: "window_uninspected",
                    message: "I can't tell where \(app)'s password fields are right now, so I won't drag; nothing was sent.")
            }
            landed = at.json
            reply = try await bound(context: context) { context in await four.performPointer(
                verb == "right_click" ? "click" : verb, at: at, to: to, saying: "\(app) at \(Int(at.x)),\(Int(at.y))",
                destination: to.map { "\(Int($0.x)),\(Int($0.y))" }, before: sighting, seconds: nil, holding: nil,
                button: verb == "right_click" ? "right" : nil, attention: nil,
                secrets: (secrets ?? []).map { MacAXFrame(x: $0.x + window.x, y: $0.y + window.y, w: $0.w, h: $0.h) }, confirm: false, turn: turn,
                    context: context) }
        case "key", "hold", "down", "up":
            guard case .string(let keys)? = args["keys"], !keys.isEmpty else {
                throw SenseFailure(code: "bad_input", message: "hand.\(verb) takes keys, such as \"w\" or \"cmd+s\".")
            }
            let gesture = verb == "key" ? verb : verb == "hold" ? "hold_key" : "key_" + verb
            var body: [String: JSONValue] = ["keys": .string(keys), "gesture": .string(gesture)]
            if verb == "hold" { body["seconds"] = args["seconds"] ?? .double(0.6) }
            reply = try await bound(context: context) { [body] context in await four.performHand(body: body, description: "Pressed \(keys) in \(self.app).",
                before: nil, confirm: false, turn: turn, context: context) }
        default:
            throw SenseFailure(code: "unsupported", message: "hand has click, double_click, right_click, move, drag, key, hold, down and up.")
        }
        guard reply.ok else {
            if !keepsHands(binding) { end("taken_over") }
            if let over { throw over }
            throw SenseFailure(code: reply.detail["error"]?.stringValue ?? "refused", message: reply.text, remedy: reply.detail["remedy"])
        }
        state.withLock { $0.hands += 1 }
        return .object(["screen": landed])
    }

    private func bound(context: MacOperationContext, _ work: @Sendable (MacOperationContext) async -> MacFourVerbsReply) async throws -> MacFourVerbsReply {
        let reply = try await MacActSerial.shared.holding(context: context) { context async throws -> MacFourVerbsReply in
            await MacActSerial.shared.ownInputs(self.binding)
            let seat = try await self.seated(context: context)
            return await work(context.with(\.driver, self.binding).with(\.holdsAcrossCalls, true).with(\.seat, seat))
        }
        guard let reply else { throw over ?? CancellationError() }
        return reply
    }

    private func seated(context: MacOperationContext) async throws -> MacSeat {
        if let seat = state.withLock({ $0.seat }) {
            try seat.renew()
            return seat
        }
        if let over { throw over }
        let seat = try MacSeat.take(pid: pid, window: sighting.window?.nativeWindow, named: true, looking: false, pinned: true, turn: turn, context: context)
        let kept = state.withLock { state in
            if state.ended == nil { state.seat = seat }
            return state.ended == nil
        }
        guard kept else {
            await settle { await seat.leave(context: context.settling()) }
            throw over ?? CancellationError()
        }
        return seat
    }

}
