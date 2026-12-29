import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import AppKit
import ApplicationServices
import SenseCore
import NativeAgentShared
// Blueprint: | `MacFourVerbs+Act.swift` | Named act admission, pending batch evidence, window binding and choice of one attempt or a burst |

extension MacFourVerbs {

    @concurrent public func act(
        verb rawVerb: String, target: String, text: String? = nil, mode: MacTypeMode = .replace,
        to destination: String? = nil, toApp destinationApp: String? = nil, seconds: Double? = nil,
        repeat requestedRepeat: Int? = nil, interval: Double? = nil, holding: String? = nil,
        button: String? = nil, scrollAmount: Int? = nil, app: String? = nil, window: String? = nil, front: Bool = false,
        steps: [MacActStep] = [], again: Bool = false, place: MacImagePlace? = nil, turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        if let seconds, !seconds.isFinite || !(0...10).contains(seconds) {
            return .init(ok: false, text: "seconds must be a finite number in 0...10; nothing was sent.",
                detail: ["error": .string("invalid_duration"), "effects": .string("none")])
        }
        if let interval, !interval.isFinite || interval < 0 {
            return .init(ok: false, text: "interval must be a finite nonnegative number; nothing was sent.",
                detail: ["error": .string("invalid_interval"), "effects": .string("none")])
        }
        var prepared = context
        if let flowRoot { prepared.dataRoot = flowRoot }
        if !steps.isEmpty, context.batchFrames == nil {
            var frames: [String: MacLookFrame] = [:]
            for id in Set(steps.compactMap(\.frameID)) {
                if let frame = await MacLookFrameStore.shared.frame(frameId: id, context: prepared) { frames[id] = frame }
            }
            if steps.contains(where: { $0.handle != nil && $0.frameID == nil }),
               let latest = await MacLookFrameStore.shared.latestFrameId(context: prepared),
               let frame = await MacLookFrameStore.shared.frame(frameId: latest, context: prepared) {
                frames[""] = frame
                frames[latest] = frame
            }
            var images: [String: (id: String, geometry: MacScreenViewGeometry)] = [:]
            for place in steps.compactMap(\.place) {
                guard let image = MacImageFrames.frame(place.image, turn: turn) else { continue }
                images[place.image ?? ""] = image
                images[image.id] = image
            }
            prepared.batchFrames = frames
            prepared.batchImages = images
        }
        let context = prepared
        let request: [String: JSONValue] = ["verb": .string(rawVerb), "app": app.map(JSONValue.string) ?? .null,
                                           "holding": holding.map(JSONValue.string) ?? .null]
        do {
            if steps.isEmpty, let refusal = try await MacAppActGate.requestRefusal(tool: "act", input: request, dataRoot: context.dataRoot, turn: turn,
                context: context) {
                return MacFourVerbsReply(ok: false, text: refusal.message, detail: refusal.fields)
            }
        } catch {
            return MacFourVerbsReply(ok: false, text: "The action was cancelled before it started.",
                detail: ["status": .string("cancelled"), "effects": .string("none")])
        }
        if steps.isEmpty, Self.parseVerb(rawVerb).0 == "key",
           (try? MacKeySyntax.parseChords(Self.keySpec(target) ?? target)) == nil,
           let holding, let chords = try? MacKeySyntax.parseChords(holding),
           chords.count == 1, !chords[0].modifiers.isEmpty {
            return .init(ok: false,
                text: "For key, target is the chord; app names the application. Nothing was pressed. Use next_call.",
                detail: ["error": .string("key_chord_in_holding"), "effects": .string("none"),
                    "next_call": .object(["tool": .string("app"), "input": .object([
                        "action": .string("mac.act"), "args": .object([
                            "app": .string(app ?? target), "verb": .string("key"), "target": .string(holding)])])])])
        }
        let sent = steps.isEmpty ? SentInput() : nil
        let serialReply = await self.holdingActSerial(sent: sent, turn: turn, context: context) { context in
            let reply = await self.actHoldingSerial(verb: rawVerb, target: target, text: text, mode: mode, to: destination,
                toApp: destinationApp, seconds: seconds, repeat: requestedRepeat, interval: interval, holding: holding, button: button,
                scrollAmount: scrollAmount, app: app, window: window, front: front, steps: steps, again: again, place: place, turn: turn,
                context: context)
            if let refusal = context.driver?.takeAppActRefusal() {
                return MacFourVerbsReply(ok: false, text: refusal.message, detail: refusal.fields)
            }
            return reply
        }
        return serialReply ?? .init(ok: false, text: "The action was cancelled before it started.", detail: ["error": .string("cancelled")])
    }

    func settledBySight(_ reply: MacFourVerbsReply, context: MacOperationContext) async -> MacFourVerbsReply {
        guard reply.ok, reply.detail["saw"] != nil, reply.detail["verification"] == .string(MotorVerificationState.notRequired.rawValue),
              let operationId = Self.string(reply.detail["operationId"]) else { return reply }
        do { try await MacControlOperationStore(dataRoot: context.dataRoot).settleBySight(operationId: operationId) }
        catch {
            var detail = reply.detail
            detail["operation_record_error"] = .string([Self.string(detail["operation_record_error"]), error.localizedDescription]
                .compactMap { $0 }.joined(separator: "; "))
            return MacFourVerbsReply(ok: reply.ok, text: reply.text, detail: detail)
        }
        return reply
    }

    private static func pendingStepRefusal(_ steps: [MacActStep], verb rawVerb: String, target: String, flow: ActFlow?,
                                           context: MacOperationContext) -> MacFourVerbsReply? {
        for (index, step) in steps.enumerated() where flow?.kept(index) != true {
            let missing: (code: String, what: String)? = if step.handle != nil, context.batchFrames?[step.frameID ?? ""] == nil {
                (code: (step.frameID == nil ? MacLookFrameStore.ResolveFailure.noFrame : .staleFrame).rawValue,
                 what: step.frameID.map { "look \($0)" } ?? "a look from this session")
            } else if let place = step.place, context.batchImages?[place.image ?? ""] == nil {
                (code: "unknown_image", what: place.image.map { "image \($0)" }
                    ?? (flow?.landed.isEmpty == false ? "the original image for this stopped batch" : "an image from this session"))
            } else { nil }
            guard let missing else { continue }
            return .init(ok: false,
                text: "Step \(index + 1) depends on \(missing.what), which I no longer hold, so no step ran; use a current look.",
                detail: ["error": .string(missing.code), "effects": .string("none"), "requested_events_emitted": .int(0),
                         "failed_step": .int(Int64(index + 1)), "steps_completed": .int(0), "steps_total": .int(Int64(steps.count))])
        }
        return steps.isEmpty && rawVerb != "wait" ? Self.unknownVerb(rawVerb, target: target) : nil
    }

    private func actHoldingSerial(
        verb rawVerb: String, target: String, text: String?, mode: MacTypeMode, to destination: String?, toApp destinationApp: String?,
        seconds: Double?, repeat requestedRepeat: Int?, interval: Double?, holding: String?, button: String?, scrollAmount: Int?,
        app: String?, window: String?, front: Bool, steps: [MacActStep], again: Bool, place: MacImagePlace?, turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        let continuation = turn.macContinuation.flatMap { $0.isPending ? $0 : nil }
        if let continuation, let refusal = continuation.refusal(context: context) {
            var detail: [String: JSONValue] = ["error": .string("continuation_unavailable")]
            detail["remedy"] = continuation.refusalOutput(refusal)["remedy"]
            return .init(ok: false, text: refusal, detail: detail)
        }
        if let continuation, let app, let captured = continuation.app,
           app.caseInsensitiveCompare(captured.name) != .orderedSame,
           app.caseInsensitiveCompare(captured.bundleIdentifier ?? "") != .orderedSame {
            return .init(ok: false, text: continuation.modelContext(context: context),
                detail: ["error": .string("continuation_target_mismatch")])
        }
        var open: Experience?
        if !again, !steps.isEmpty, let root = flowRoot, let session = flowSession {
            do { open = try await Flow.open(root, scope: Self.actFlowScope(session)) } catch {
                return .init(ok: false,
                    text: "I can't read which steps the stopped batch already did (\(error.localizedDescription)). "
                        + "No steps ran. Inspect the app to identify the remaining steps.",
                    detail: ["error": .string("flow_unreadable"), "effects": .string("none")])
            }
        }
        let savedID = open.flatMap { ActFlow.implicit(in: Flow.landed($0)).image }
        var imageApp: String?
        if app == nil, window == nil, let first = steps.first?.place {
            func owner(_ id: String?) -> String? {
                id.flatMap { MacImageFrames.app(at: MacImagePlace(image: $0, at: first.at), turn: turn) }
            }
            imageApp = owner(first.image ?? context.batchImages?[""]?.id)
            if first.image == nil, let open {
                guard let savedApp = owner(savedID) else {
                    return .init(ok: false, text: "I can't identify the stopped batch's original image and app. Inspect the screen before starting a new batch.",
                        detail: ["error": .string("unknown_image"), "effects": .string("none")])
                }
                if savedApp != imageApp, let digests = try? Self.actStepDigests(steps, app: savedApp),
                   ActFlow(digests: digests).continues(Flow.landed(open)) {
                    imageApp = savedApp
                }
            }
        }
        let named = (continuation?.app?.bundleIdentifier ?? continuation?.app?.name ?? app ?? imageApp)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let anchor = named ?? (window == nil ? nil : MacKeyFront.app().flatMap { $0.bundleIdentifier ?? $0.localizedName })
        guard anchor != nil || window == nil else {
            return .init(ok: false, text: "I can't tell which app is in front, so I can't look for that window. Nothing was sent.",
                detail: ["error": .string("front_unknown"), "effects": .string("none")])
        }
        let batchFront: (pid: Int32, bundleIdentifier: String?)?
        if anchor == nil, !steps.isEmpty {
            guard let foreground = MacKeyFront.app(), foreground.pid > 0 else {
                return .init(ok: false, text: "I can't identify the foreground app for this batch. No steps ran.",
                    detail: ["error": .string("front_unknown"), "effects": .string("none")])
            }
            batchFront = (foreground.pid, foreground.bundleIdentifier)
        } else {
            batchFront = nil
        }
        var flow: ActFlow?
        if !steps.isEmpty, flowRoot != nil, flowSession != nil {
            do {
                flow = ActFlow(digests: try Self.actStepDigests(steps, app: anchor ?? batchFront?.bundleIdentifier))
            } catch {
                return .init(ok: false,
                    text: "I couldn't encode these action steps (\(error.localizedDescription)); none ran. Correct the supplied values before continuing.",
                    detail: ["error": .string("act_steps_encoding_failed"), "effects": .string("none")])
            }
            if let open, flow?.continues(Flow.landed(open)) == true {
                flow?.landed = Flow.landed(open)
                flow?.at = open.updatedAt ?? open.at
            }
        }
        var heldImages = context.batchImages
        let usesImplicitImage = steps.contains { $0.place != nil && $0.place?.image == nil }
        if usesImplicitImage {
            if let flow, !flow.landed.isEmpty {
                let pinned = savedID.flatMap { heldImages?[$0] ?? MacImageFrames.frame($0, turn: turn) }
                heldImages?[""] = pinned
                if let pinned { heldImages?[pinned.id] = pinned }
            }
            flow?.implicitImageID = heldImages?[""]?.id
        }
        let context = context.with(\.batchImages, heldImages)
        if let refusal = Self.pendingStepRefusal(steps, verb: rawVerb, target: target, flow: flow, context: context) { return refusal }
        let run: (String?, SeatExpectation?, Sighting?, MacOperationContext) async -> MacFourVerbsReply = { anchorApp, expect, seen, context in
            let pid = expect?.pid ?? seen?.pid
            var flow = flow
            if !steps.isEmpty, let stopped = flow {
                let key = ActFlow.windowKey(context)
                let mismatched = steps.contains { step in
                    guard step.handle != nil, let frame = context.batchFrames?[step.frameID ?? ""] else { return false }
                    guard let held = frame.windowIdentity, let native = held.nativeWindow else { return true }
                    return native != context.seat?.element || !held.holdsDocument(context: context)
                }
                if mismatched {
                    return .init(ok: false, text: "A handle belongs to a different window or document. No steps ran.",
                        detail: ["error": .string("sighted_window_changed"), "effects": .string("none")])
                }
                if !stopped.landed.isEmpty, key == nil || key != ActFlow.implicit(in: stopped.landed).window {
                    return .init(ok: false, text: "I can't confirm this is the stopped batch's document. No steps ran. Check what remains or use again:true to start over.",
                        detail: ["error": .string("continuation_target_mismatch"), "effects": .string("none"), "steps_completed": .int(0)])
                }
                flow?.implicitWindow = key
            }
            return await self.answering(pid: pid, spare: Self.maximumActSteps - max(1, steps.count), context: context) { context in
                await self.judgingAct(pid: pid, admitted: context.actWindow ?? seen?.window, turn: turn, context: context) {
                    if !steps.isEmpty {
                        return await self.actSteps(steps, app: anchorApp, expect: expect, seen: seen, flow: flow, turn: turn, context: context)
                    }
                    let reply = await self.actCore(
                        verb: rawVerb, target: target, text: text, mode: mode, to: destination, toApp: destinationApp,
                        seconds: seconds, repeat: requestedRepeat, interval: interval, holding: holding,
                        button: button, scrollAmount: scrollAmount, app: anchorApp, expect: expect, seen: seen, place: place,
                        turn: turn, context: context)
                    self.dropStoppedBatch(after: reply)
                    return reply
                }
            }
        }
        let verbs = steps.isEmpty ? [rawVerb] : steps.filter { !$0.waitsOnly }.map(\.verb)
        let looking = verbs.allSatisfy { Self.parseVerb($0).0 == "scroll" }
        guard let anchor else {
            guard let front = batchFront?.pid ?? MacKeyFront.app()?.pid, !PersonOnlyWindows.isOwnProcess(front) else {
                return await run(nil, batchFront.map { ($0.pid, nil) }, nil, context)
            }
            return await seated(pid: front, named: false, looking: looking, turn: turn, context: context) { context in
                await run(nil, (front, nil), nil, context)
            }
        }
        if window == nil, context.actWindow == nil, MacDockItems.answers(to: anchor) { return await run(anchor, nil, nil, context) }
        let first = steps.first ?? MacActStep(verb: rawVerb, target: target, place: place)
        let needsWindow = first.place == nil && !Self.isMenuPath(first.target) && Self.parseVerb(first.verb).0 != "key" && !Self.pressMeansKey(first.target)
        let opening: (() async -> AppOpening)? = flow?.landed.isEmpty == false ? nil
            : { await self.openApplication(anchor, turn: turn, context: context) }
        let reply = await actOnApp(
            anchor, window: window, seek: first.target, needsWindow: needsWindow, front: front, looking: looking, open: opening,
            turn: turn, context: context) { await run(nil, $0, $1, $2) }
        if steps.isEmpty, mode == .replace, reply.detail["status"] == .string("in_process_route") {
            return Self.ownAppRoute(verb: rawVerb, target: target, text: text)
        }
        return reply
    }

    private func actCore(
        verb rawVerb: String, target: String, text: String?, mode: MacTypeMode, to destination: String?, toApp destinationApp: String?,
        seconds: Double?, repeat requestedRepeat: Int?, interval: Double?, holding: String?, button: String?, scrollAmount: Int?,
        app: String?, expect: SeatExpectation?, seen: Sighting?, place: MacImagePlace?, turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        let plan = RepeatPlan(requestedInput: requestedRepeat ?? 1, seconds: seconds, interval: interval)
        if place != nil, plan.requested > 1 {
            return MacFourVerbsReply(ok: false,
                text: "A point can't be found again between attempts, so repeat doesn't apply to it. Nothing was sent.",
                detail: ["error": .string("repeat_with_point")])
        }
        let carry = SightCarry()
        carry.last = seen ?? turn.macActSight?.remove()
        let context = context.with(\.actSight, carry)
        let attempt: (BurstAttention?, MacOperationContext) async -> MacFourVerbsReply = { attention, context in
            await self.actOnce(verb: rawVerb, target: target, text: text, mode: mode, to: destination, toApp: destinationApp,
                seconds: seconds, holding: holding, button: button, scrollAmount: scrollAmount,
                attention: attention, app: app, expect: expect, carry: carry, place: place, turn: turn, context: context)
        }
        if plan.attempts == 1 { return await attempt(nil, context) }
        return await repeatAct(plan, verb: rawVerb, target: target, holding: holding, button: button,
            turn: turn, context: context, attempt: attempt)
    }

    package static func outcomeUnknown(_ reply: MacFourVerbsReply) -> Bool {
        let status = string(reply.detail["status"])
        let state = string(reply.detail["operationState"])
        let noEffects = reply.detail["effects"] == .string("none")
            || reply.detail["effects_may_have_occurred"] == .bool(false)
        return !reply.ok && (inputLeftTheHand(reply)
            || reply.detail["effects"] == .string("unknown") || reply.detail["effects"] == .string("partial")
            || reply.detail["effects"] == .string("occurred")
            || bool(reply.detail["ax_emission_attempted"]) == true
            || array(reply.detail["ax_outcomes"]).contains { bool(object($0)["ax_emission_attempted"]) == true }
            || bool(reply.detail["ax_delivered"]) == true
            || bool(reply.detail["outcome_unknown"]) == true
            || status.map({ ["wrong_target", "acted_on_different_target", "acted_mismatch", "acted_unobserved", "outcome_unknown"].contains($0) }) == true
            || (!noEffects && state.map({ ["started", "cancel_requested", "outcome_unknown", "timed_out", "failed"].contains($0) }) == true))
    }

    static let worldChangedRefusals: Set<String> = ["window_drifted", "stale_frame", "front_window_changed", "window_not_key",
        "focus_moved", "target_point_obstructed", "unknown_image"]

    public static func establishingWhereInputWentOut(_ reply: MacFourVerbsReply) -> MacFourVerbsReply {
        guard !reply.ok, let code = string(reply.detail["error"]), worldChangedRefusals.contains(code),
              inputLeftTheHand(reply) || bool(reply.detail["ax_delivered"]) == true || bool(reply.detail["ax_emission_attempted"]) == true
        else { return reply }
        return MacFourVerbsReply(ok: false, text: reply.text
            + "\nInput already went out before this stopped, and it was not sent again.",
            detail: reply.detail)
    }
    public static func inputWentOut(_ reply: MacFourVerbsReply) -> Bool {
        (int(reply.detail["requested_events_emitted"]) ?? 0) > 0 || (int(reply.detail["posted_events"]) ?? 0) > 0
            || bool(reply.detail["ax_delivered"]) == true
    }
}
