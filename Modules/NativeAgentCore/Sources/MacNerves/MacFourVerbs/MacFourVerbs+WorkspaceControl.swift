import AppKit
import NativeAgentCore
import SenseCore
import Foundation
import PersistenceCore
import NativeAgentShared

// Blueprint: | `MacFourVerbs+WorkspaceControl.swift` | `MacFourVerbs`: One verb vocabulary and exact frame/handle admission with canonical effects |

extension MacFourVerbs {
    public static let selectionVerbs = MacActVerb.allCases.map(\.rawValue) + ["press"]
    public static let actionVerbs = Array(Set(selectionVerbs + PhysicalVerb.allCases.map(\.rawValue))).sorted()

    static func offeredVerbs(_ verbs: [String]) -> [String] {
        verbs.filter { actionVerbs.contains($0) }
    }

    public func actNativeSurface(verb: String, target: String, app: String,
                                 label: String? = nil, text: String? = nil, mode: MacTypeMode = .replace, turn: Turn,
                                     context: MacOperationContext) async -> MacFourVerbsReply {
        await context.holding(\.nativeSurfaceApp, app) { context in
            await context.holding(\.nativeSurfaceLabel, label) { context in
                await act(verb: verb, target: target, text: text, mode: mode, app: app, turn: turn, context: context)
            }
        }
    }

    public func actSelection(verb: String, handle: String, frameID: String,
                             text: String? = nil, mode: MacTypeMode = .replace, direction: String? = nil, scrollAmount: Int? = nil,
                             app: String? = nil, after: JSONValue? = nil, cleanup: JSONValue? = nil,
                             turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        if context.holdsActSerial {
            return await actSelectionHoldingSerial(verb: verb, handle: handle, frameID: frameID, text: text, mode: mode,
                direction: direction, scrollAmount: scrollAmount, app: app, after: after, cleanup: cleanup,
                dropsFlow: false, turn: turn, context: context)
        }
        let reply = await MacActSerial.shared.holding(context: context) { context async throws(Never) -> MacFourVerbsReply in
            await self.actSelectionHoldingSerial(verb: verb, handle: handle, frameID: frameID, text: text, mode: mode,
                direction: direction, scrollAmount: scrollAmount, app: app, after: after, cleanup: cleanup,
                dropsFlow: true, turn: turn, context: context)
        }
        return reply ?? .init(ok: false, text: "The action was cancelled before it started.", detail: ["error": .string("cancelled")])
    }

    private func actSelectionHoldingSerial(verb: String, handle: String, frameID: String, text: String?, mode: MacTypeMode,
                                           direction: String?, scrollAmount: Int?, app: String?, after: JSONValue?, cleanup: JSONValue?,
                                           dropsFlow: Bool, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        await MacActSerial.shared.ownInputs(context.driver)
        if dropsFlow, let root = flowRoot, let session = flowSession { Flow.dropped(root, scope: Self.actFlowScope(session)) }
        let verb = verb == "press" ? "click" : verb
        guard Self.selectionVerbs.contains(verb) else {
            return .init(ok: false, text: "A handle cannot use \"\(verb)\". Allowed verbs: "
                + Self.selectionVerbs.joined(separator: ", ") + ". Nothing was sent.",
                detail: ["error": .string("unsupported_selection_verb"), "verb": .string(verb),
                         "allowed_verbs": .array(Self.selectionVerbs.map(JSONValue.string))])
        }
        guard !handle.isEmpty, !frameID.isEmpty else {
            return .init(ok: false, text: "That selection is incomplete. Look again and select a current control.",
                         detail: ["error": .string("invalid_screen_selection")])
        }
        var body: [String: JSONValue] = ["verb": .string(verb), "handle": .string(handle), "frame_id": .string(frameID)]
        if let app {
            guard let frame = await MacLookFrameStore.shared.frame(frameId: frameID, context: context) else {
                let stale = MacLookFrameStore.ResolveFailure.staleFrame
                return .init(ok: false, text: stale.guidance + " Nothing was sent.", detail: ["error": .string(stale.rawValue)])
            }
            let named = [frame.appName, frame.bundleId].compactMap({ $0 }).contains { $0.caseInsensitiveCompare(app) == .orderedSame }
            let installed = named ? nil : (try? MacApplications.installedApplicationURL(named: app))?.standardizedFileURL
            guard named || (installed != nil
                && installed == frame.pid.flatMap({ NSRunningApplication(processIdentifier: $0) })?.bundleURL?.standardizedFileURL) else {
                return .init(ok: false, text: "That handle does not identify the requested app. Nothing was sent; read its screen again.",
                    detail: ["error": .string("selection_app_mismatch")])
            }
            body["background"] = .bool(frame.pid != NSWorkspace.shared.frontmostApplication?.processIdentifier)
        } else if let pid = await MacLookFrameStore.shared.frame(frameId: frameID, context: context)?.pid {
            body["background"] = .bool(pid != NSWorkspace.shared.frontmostApplication?.processIdentifier)
        }
        if let text { body["text"] = .string(text) }
        body["mode"] = .string(mode.rawValue)
        if let direction { body["direction"] = .string(direction) }
        if let scrollAmount { body["scroll_amount"] = .int(Int64(scrollAmount)) }
        body["after"] = after
        body["cleanup"] = cleanup
        let postRead = MacSightCaptureBinding(frameID: UUID().uuidString)
        do {
            let result = try await context.holding(\.capture, postRead) {
                context in try await host.dispatch(action: "act", body: body, turn: turn, context: context)
            }
            var detail = Self.operationDetail(result, app: postRead.walked?.read.app?.bundleIdentifier ?? postRead.walked?.read.app?.name)
            let output = Self.object(result.output)
            let effect = Self.effectWords(output: output)
            let mismatch = effect.status == "acted_mismatch"
            let verified = result.ok && output["verified"] == .bool(true)
            var receipt = Self.object(result.toJSON(readContent: context.readContent))
            if !result.ok { detail["error"] = .string(result.error ?? "selection_refused") }
            let screen: String?
            if let acted = postRead.walked?.read.app,
               case .seen(let after) = await sight(part: nil, app: acted.bundleIdentifier ?? acted.name, observed: postRead, turn: turn, context: context) {
                screen = after.render
                receipt["output"] = .object(output.filter { !["frame_id", "frame_ttl_seconds", "glance", "how_to_read"].contains($0.key) })
            } else if let glance = output["glance"]?.nonblankString {
                var view = "raw view · accessibility · " + glance
                if let id = output["frame_id"]?.nonblankString {
                    if await MacLookFrameStore.shared.latestFrameId(context: context) == id {
                        view += " · frame_id: " + id
                    } else {
                        let guidance = "The glance's frame is no longer current. Use mac.look for current handles."
                        var fields = output
                        fields["frame_id"] = .null
                        fields["frame_ttl_seconds"] = nil
                        fields["how_to_read"] = .string(guidance)
                        receipt["output"] = .object(fields)
                        view += " · " + guidance
                    }
                }
                screen = view
            } else {
                screen = output["how_to_read"]?.nonblankString.map { "raw view · accessibility · " + $0 }
            }
            detail["selection_result"] = .object(receipt)
            if result.error == "needs_front" {
                let refusal = Self.needsFront(Self.string(output["needs_front_reason"]) ?? "it needs real input to the window in front",
                    app: app ?? postRead.walked?.read.app?.name, screen: screen, delivered: Self.bool(output["ax_delivered"]) == true)
                return .init(ok: false, text: refusal.text, detail: detail.merging(refusal.detail) { _, new in new })
            }
            return .init(ok: result.ok && !mismatch,
                text: (result.ok
                    ? (mismatch ? "The selected effect did not match. "
                        : verified ? "Verified: " : "The selected input was delivered. ") + effect.sentence
                    : (output["performed"] == .bool(false) ? "The selected action did not run: " : "The selected action is unverified: ")
                        + (Self.string(output["status_note"]) ?? Self.string(output["detail"])
                        ?? Self.string(output["guidance"]) ?? result.error ?? effect.sentence))
                    + (screen.map { "\n" + $0 } ?? ""),
                detail: detail)
        } catch {
            return Self.unknownActionReply(error, operation: "the selected action",
                app: postRead.walked?.read.app?.bundleIdentifier ?? postRead.walked?.read.app?.name)
        }
    }
}
