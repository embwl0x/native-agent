import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import AppKit
import ApplicationServices
import SenseCore
import NativeAgentShared
// Blueprint: | `MacFourVerbs+Act.swift` | `MacFourVerbs`, `act`, `actHoldingSerial`, `addAttention`: Deadline-bound named acts, repetition and effect receipts held under `holdingActSerial`; a batch holds every look and image its steps name before step one, a bare handle step the latest look, a resumed one the latest look of the window the flow recorded; a refusal after a changed world says when input already went out; the act held under the act serial is its own stage; a named act may read and act in one of the app's windows by its title |

extension MacFourVerbs {

    @concurrent public func act(
        verb rawVerb: String,
        target: String,
        text: String? = nil,
        mode: MacTypeMode = .replace,
        to destination: String? = nil,
        toApp destinationApp: String? = nil,
        seconds: Double? = nil,
        repeat requestedRepeat: Int? = nil,
        interval: Double? = nil,
        holding: String? = nil,
        button: String? = nil,
        scrollAmount: Int? = nil,
        app: String? = nil,
        window: String? = nil,
        front: Bool = false,
        steps: [MacActStep] = [],
        again: Bool = false,
        place: MacImagePlace? = nil,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        if let seconds, !seconds.isFinite || !(0...10).contains(seconds) {
            return .init(ok: false, text: "seconds must be a finite number in 0...10; nothing was sent.",
                detail: ["error": .string("invalid_duration"), "effects": .string("none")])
        }
        if let interval, !interval.isFinite || interval < 0 {
            return .init(ok: false, text: "interval must be a finite nonnegative number; nothing was sent.",
                detail: ["error": .string("invalid_interval"), "effects": .string("none")])
        }
        if let flowRoot, context.dataRoot != flowRoot {
            return await context.holding(\.dataRoot, flowRoot) { context in
                await act(verb: rawVerb, target: target, text: text, mode: mode, to: destination,
                    toApp: destinationApp, seconds: seconds, repeat: requestedRepeat, interval: interval,
                    holding: holding, button: button, scrollAmount: scrollAmount, app: app, window: window, front: front,
                    steps: steps, again: again, place: place, turn: turn, context: context)
            }
        }
        if !steps.isEmpty, context.batchFrames == nil {
            var frames: [String: MacLookFrame] = [:]
            for id in Set(steps.compactMap(\.frameID)) {
                if let frame = await MacLookFrameStore.shared.frame(frameId: id, context: context) { frames[id] = frame }
            }
            if steps.contains(where: { $0.handle != nil && $0.frameID == nil }),
               let latest = await MacLookFrameStore.shared.latestFrameId(context: context),
               let frame = await MacLookFrameStore.shared.frame(frameId: latest, context: context) {
                frames[""] = frame
                frames[latest] = frame
            }
            var images: [String: (id: String, geometry: MacScreenViewGeometry)] = [:]
            for place in steps.compactMap(\.place) {
                guard let image = MacImageFrames.frame(place.image, turn: turn) else { continue }
                images[place.image ?? ""] = image
                images[image.id] = image
            }
            return await context.with(\.batchImages, images).holding(\.batchFrames, frames) { context in
                await act(verb: rawVerb, target: target, text: text, mode: mode, to: destination,
                    toApp: destinationApp, seconds: seconds, repeat: requestedRepeat, interval: interval,
                    holding: holding, button: button, scrollAmount: scrollAmount, app: app, window: window, front: front,
                    steps: steps, again: again, place: place, turn: turn, context: context)
            }
        }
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
        let reply = await { () async -> MacFourVerbsReply in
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
            if context.driver == nil {
                let binding: MacDriverBinding
                do { binding = try await MacAttentionSessionStore.shared.bindDriver() }
                catch {
                    let failure = SenseFailure(error)
                    return .init(ok: false, text: failure.message, detail: [
                        "error": .string(failure.code), "effects": .string("none"),
                        "remedy": failure.remedy ?? .null])
                }
                return await withTaskCancellationHandler {
                    defer { binding.releaseHeldInputs() }
                    return await context.holding(\.driver, binding) { context in
                        await act(verb: rawVerb, target: target, text: text, mode: mode,
                                  to: destination, toApp: destinationApp, seconds: seconds,
                                  repeat: requestedRepeat, interval: interval, holding: holding,
                                  button: button, scrollAmount: scrollAmount, app: app, window: window, front: front, steps: steps, again: again,
                                  place: place, turn: turn, context: context)
                    }
                } onCancel: { binding.cancel() }
            }
            let sent = steps.isEmpty ? SentInput() : nil
            let serialReply = await self.holdingActSerial(sent: sent, context: context) { context in
                let acted = await self.actHoldingSerial(verb: rawVerb, target: target, text: text, mode: mode, to: destination,
                    toApp: destinationApp, seconds: seconds, repeat: requestedRepeat, interval: interval, holding: holding, button: button,
                    scrollAmount: scrollAmount, app: app, window: window, front: front, steps: steps, again: again, place: place, turn: turn,
                    context: context)
                return await settle {
                    let failures = await MacAppMapStore.shared.flush()
                    guard !failures.isEmpty else { return acted }
                    var detail = acted.detail
                    detail["app_map_saved"] = .bool(false)
                    detail["app_map_persistence_errors"] = .object(failures.mapValues(JSONValue.string))
                    let errors = failures.keys.sorted().compactMap { failures[$0] }.joined(separator: "; ")
                    return MacFourVerbsReply(ok: acted.ok, text: acted.text + "\nApp-map changes were not saved: " + errors, detail: detail)
                }
            }
            guard let serialReply else { return .init(ok: false, text: "The action was cancelled before it started.", detail: ["error": .string("cancelled")]) }
            return sent?.describing(serialReply) ?? serialReply
        }()
        if let refusal = context.driver?.takeAppActRefusal() {
            var detail = refusal.fields
            detail["foreground_readback"] = reply.detail["foreground_readback"]
            return MacFourVerbsReply(ok: false, text: refusal.message, detail: detail)
        }
        return reply
    }

    func settledBySight(_ reply: MacFourVerbsReply, context: MacOperationContext) async -> MacFourVerbsReply {
        guard reply.ok, reply.detail["saw"] != nil, reply.detail["verification"] == .string(MotorVerificationState.notRequired.rawValue),
              let operationId = Self.string(reply.detail["operationId"]) else { return reply }
        do { try await MacControlOperationStore(dataRoot: context.dataRoot).settleBySight(operationId: operationId) }
        catch {
            var detail = reply.detail
            detail["operation_record_error"] = .string(error.localizedDescription)
            return MacFourVerbsReply(ok: reply.ok, text: reply.text, detail: detail)
        }
        return reply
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
        if app == nil, let first = steps.first?.place {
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
        let anchor = (continuation?.app?.bundleIdentifier ?? continuation?.app?.name ?? app ?? imageApp)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let batchFront: (pid: Int32, bundleIdentifier: String?)?
        if anchor == nil, !steps.isEmpty {
            guard let foreground = MacKeyFront.app(), foreground.processIdentifier > 0 else {
                return .init(ok: false, text: "I can't identify the foreground app for this batch. No steps ran.",
                    detail: ["error": .string("front_unknown"), "effects": .string("none")])
            }
            batchFront = (foreground.processIdentifier, foreground.bundleIdentifier)
        } else {
            batchFront = nil
        }
        let mayRaise = front || (PersonOnlyWindows.isShowing && context.nativeSurfaceApp == nil)
        var flow: ActFlow?
        var dropsFlow: (() -> Void)?
        if let root = flowRoot, let session = flowSession {
            let scope = Self.actFlowScope(session)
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
            } else {
                dropsFlow = { Flow.dropped(root, scope: scope) }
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
        let bare = steps.indices.filter { steps[$0].handle != nil && steps[$0].frameID == nil }
        if !bare.isEmpty {
            let window = ActFlow.windowKey(context.batchFrames?[""])
            if let stopped = flow, !stopped.landed.isEmpty, bare.contains(where: { !stopped.kept($0) }),
               window == nil || window != ActFlow.implicit(in: stopped.landed).window {
                return .init(ok: false,
                    text: "The latest look is not of the window this stopped batch was acting on, so no step ran. Look at that window "
                        + "and send the remaining steps, or use again:true to run them all again.",
                    detail: ["error": .string(MacLookFrameStore.ResolveFailure.staleFrame.rawValue), "effects": .string("none"),
                             "requested_events_emitted": .int(0), "steps_completed": .int(0), "steps_total": .int(Int64(steps.count))])
            }
            flow?.implicitWindow = window
        }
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
        dropsFlow?()
        let run: ([MacActStep], String?, FrontExpectation?, Sighting?) async -> MacFourVerbsReply = { steps, anchorApp, expect, seen in
            await context.holding(\.requiredFrontPid, expect?.pid) { context in await context.holding(\.foregroundRequested, mayRaise) { context in
                return await self.judgingAct(pid: expect?.pid ?? seen?.pid, turn: turn, context: context) {
                    if !steps.isEmpty {
                        return await self.actSteps(steps, app: anchorApp, expect: expect, seen: seen, flow: flow, turn: turn, context: context)
                    }
                    return await self.actCore(
                        verb: rawVerb, target: target, text: text, mode: mode, to: destination, toApp: destinationApp,
                        seconds: seconds, repeat: requestedRepeat, interval: interval, holding: holding,
                        button: button, scrollAmount: scrollAmount, app: anchorApp, window: window, expect: expect, seen: seen, place: place,
                        turn: turn, context: context)
                }
            } }
        }
        guard let anchor else {
            let front = batchFront?.pid ?? (context.actAfter == nil ? nil : MacKeyFront.app()?.processIdentifier)
            let expect: FrontExpectation? = front.map { ($0, nil) }
            return Self.withUncertainActionOutcome(await run(steps, nil, expect, nil))
        }
        let missBefore: ([MacActStep], Sighting?) async -> MacFourVerbsReply? = { steps, seen in
            for (index, step) in (steps.isEmpty ? [MacActStep(verb: rawVerb, target: target)] : steps).enumerated() where steps.isEmpty || !step.waitsOnly {
                guard let bad = Self.unknownVerb(step.verb, target: step.target) else { continue }
                guard !steps.isEmpty else { return bad }
                return MacFourVerbsReply(
                    ok: false, text: "Step \(index + 1): " + bad.text,
                    detail: bad.detail.merging(["failed_step": .int(Int64(index + 1)), "steps_completed": .int(0)]) { _, new in new }
                )
            }
            guard let seen else { return nil }
            guard !steps.isEmpty else { return await self.missBeforeRaise(verb: rawVerb, target: target, in: seen, turn: turn, context: context) }
            guard let at = steps.indices.first(where: { flow?.kept($0) != true }) else { return nil }
            let first = steps[at]
            if first.handle != nil || first.place != nil || first.waitsOnly { return nil }
            if let kept = steps.indices.last(where: { flow?.kept($0) == true }), steps[kept].until != nil { return nil }
            if first.target.hasSuffix("?"), first.target.count > 1 { return nil }
            guard let miss = await self.missBeforeRaise(verb: first.verb, target: first.target, in: seen, turn: turn, context: context) else { return nil }
            let reason = Self.string(miss.detail["error"]) ?? "no_match"
            return MacFourVerbsReply(
                ok: false,
                text: Self.keptLine(flow) + "Stopped at step \(at + 1) of \(steps.count) (\(reason))\(at + 1 < steps.count ? "; the rest were not run" : "").\n" + miss.text,
                detail: miss.detail.merging([
                    "failed_step": .int(Int64(at + 1)), "steps_completed": .int(Int64(at)), "steps_total": .int(Int64(steps.count)),
                ]) { _, new in new }
            )
        }
        let first = steps.first ?? MacActStep(verb: rawVerb, target: target)
        let menuOrKey = Self.isMenuPath(first.target) || Self.parseVerb(first.verb).0 == "key" || Self.pressMeansKey(first.target)
        let opening: (() async -> AppOpening)? = flow?.landed.isEmpty == false ? nil
            : { await self.openApplication(anchor, turn: turn, context: context) }
        var reply = await actBroughtForward(
            app: anchor, window: window, seek: steps.first?.target ?? target, menuOrKey: menuOrKey, raise: mayRaise, open: opening,
            missBefore: { await missBefore(steps, $0) },
            inBack: { await run(steps, $0, nil, $1) }
        , turn: turn, context: context) { await run(steps, nil, $0, $1) }
        if front, steps.isEmpty, reply.ok {
            let lines = reply.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            reply = MacFourVerbsReply(ok: true, text: ([String(lines[0]), Self.oneCallNudge] + lines.dropFirst().map(String.init))
                .joined(separator: "\n"), detail: reply.detail)
        }
        if !mayRaise, menuOrKey, Self.windowlessApp(reply.detail) {
            let reason = "\(anchor) has no window, so its menu bar or keys need it in front"
            reply = MacFourVerbsReply(
                ok: false,
                text: "I need the screen because " + reason + ". Nothing came to the front. "
                    + "Only use front:true when the task explicitly asks to bring \(anchor) forward.\n" + reply.text,
                detail: reply.detail.merging([
                    "error": .string("needs_front"), "status": .string("needs_front"),
                    "needs_front_reason": .string(reason), "owner_front_changed": .bool(false),
                ]) { _, new in new }
            )
        }
        return Self.withUncertainActionOutcome(reply)
    }

    final class KeyBurst: Sendable {
        private let remaining: Mutex<Int>
        private let insertion = Mutex<String?>(nil)
        var expectedText: String? { insertion.withLock { $0 } }

        init(count: Int) { remaining = Mutex(count) }

        func captureInsertion(chords: [MacKeyChord], source: any MacAXActSource, context: MacOperationContext) {
            let count = remaining.withLock { count in
                defer { count = 0 }
                return count
            }
            guard count > 0, let before, !before.focusSecure, let pid = before.pid,
                  let focus = before.inputFocus, let native = focus.element, let path = before.focusPath,
                  before.nativeTargets[path]?.identity == native, let field = before.percept?.affordances.first(where: { $0.path == path }),
                  MacActClosedLoop.canType(role: field.role), !field.secret, !MacLookFrame.withheld(field.valueJSON),
                  !MacLookFrame.withheld(field.labelJSON), field.enabled != false, source is SystemMacAXActSource else { return }
            var text = ""
            for chord in chords {
                switch chord.source.lowercased() {
                case "space", "spacebar": text += " "
                case "plus": text += "+"
                default:
                    guard chord.source.count == 1 else { return }
                    text += chord.source
                }
            }
            guard !text.isEmpty, MacAXWindowIdentity.Focus.read(pid: pid, context: context) == focus else { return }
            let expected = MacAXExecutionLane.sync { () -> String? in
                guard MacControl.readableEditor(native, role: field.role, context: context),
                      let value = MacAXAttributeRead.copyRaw(native.element, kAXValueAttribute, context: context) as? String,
                      !MacScreenViewBuilder.isSecretField(role: field.role, subrole: field.subrole, label: field.label, value: value),
                      let range = MacAXAttributeRead.copyTextRange(native.element, context: context),
                      NSMaxRange(range) <= value.utf16.count else { return nil }
                return (value as NSString).replacingCharacters(in: range, with: String(repeating: text, count: count))
            }
            insertion.withLock { $0 = expected }
        }

        private let sighting = Mutex<Sighted?>(nil)
        private let focus = Mutex<MacAXWindowIdentity.Focus?>(nil)
        var windowlessFocus: MacAXWindowIdentity.Focus? {
            get { focus.withLock { $0 } }
            set { focus.withLock { $0 = newValue } }
        }
        var initial: Sighted? {
            get { sighting.withLock { $0 } }
            set { sighting.withLock { $0 = newValue } }
        }

        var before: Sighting? {
            guard case .seen(let seen)? = initial else { return nil }
            return seen
        }

    }

    private func actCore(
        verb rawVerb: String,
        target: String,
        text: String?,
        mode: MacTypeMode,
        to destination: String?,
        toApp destinationApp: String?,
        seconds: Double?,
        repeat requestedRepeat: Int?,
        interval: Double?,
        holding: String?,
        button: String?,
        scrollAmount: Int?,
        app: String?,
        window: String?,
        expect: FrontExpectation?,
        seen: Sighting?,
        place: MacImagePlace?,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        let requestedInput = requestedRepeat ?? 1
        let requested = max(1, requestedInput)
        if place != nil, requested > 1 {
            return MacFourVerbsReply(ok: false,
                text: "A point can't be found again between attempts, so repeat doesn't apply to it. Nothing was sent.",
                detail: ["error": .string("repeat_with_point")])
        }
        let accepted = min(requested, Self.maximumActRepeats)
        let pause = max(0, min(interval ?? 0, Self.maximumActIntervalSeconds))
        let perAttemptBudget = max(0, min(seconds ?? 0, 10)) + pause
        let durationBound = perAttemptBudget > 0
            ? max(1, Int(min(Double(accepted), Self.maximumActBurstSeconds / perAttemptBudget)))
            : Self.maximumActRepeats
        let attempts = min(accepted, durationBound)
        let carry = SightCarry()
        carry.last = seen ?? (window == nil ? turn.macActSight?.remove() : nil)
        let context = context.with(\.actSight, carry)
        if attempts == 1 {
            return await actOnce(
                verb: rawVerb, target: target, text: text, mode: mode,
                to: destination, toApp: destinationApp, seconds: seconds,
                holding: holding, button: button, scrollAmount: scrollAmount,
                attention: nil, app: app, window: window, expect: expect, carry: carry, place: place
            , turn: turn, context: context)
        }

        let name = Self.parseVerb(rawVerb).0
        let keys = name == "key" || (name == "press" && Self.pressMeansKey(target))
            || (name == "hold" && Self.keySpec(target) != nil)
        let keyBurst = keys ? KeyBurst(count: context.actAfter == nil && attempts == requested ? attempts : 0) : nil
        var burstContext = context.with(\.keyBurst, keyBurst)
        let attention: BurstAttention
        switch await beginBurstAttention(turn: turn, context: burstContext) {
        case .success(let lease): attention = lease
        case .failure(let message):
            return MacFourVerbsReply(
                ok: false,
                text: "I couldn't start a continuous act safely. \(message)",
                detail: ["error": .string(message.hasPrefix("human_takeover:") ? message : "continuous_attention_unavailable")]
            )
        }
        let burstStartedAt = clock.monotonicSeconds()
        var completed = 0
        var emitted: Int64 = 0
        var axDelivered = false
        var axAttempted = false
        var visiblyVerified = 0
        var sighted = 0
        var insertionVerified = false
        var runtimeLimited = false
        var finalReply: MacFourVerbsReply?
        var recordErrors: [String] = []
        for attempt in 1...attempts {
            guard !Task.isCancelled else { break }
            if attempt > 1,
               clock.monotonicSeconds() - burstStartedAt >= Self.maximumActBurstSeconds {
                runtimeLimited = true
                break
            }
            supplementalSource?.clearActPicture()
            context.actAfter?.last = nil
            let reply = await settledBySight(await actOnce(
                verb: rawVerb,
                target: target,
                text: text,
                mode: mode,
                to: destination,
                toApp: destinationApp,
                seconds: seconds,
                holding: holding,
                button: button,
                scrollAmount: scrollAmount,
                attention: attention,
                app: app,
                window: window,
                expect: expect,
                carry: carry
            , turn: turn, context: burstContext), context: burstContext)
            finalReply = reply
            if let failed = Self.string(reply.detail["operation_record_error"]) { recordErrors.append("attempt \(attempt): \(failed)") }
            emitted += Self.int(reply.detail["requested_events_emitted"]) ?? Self.int(reply.detail["posted_events"]) ?? 0
            let outcomes = Self.array(reply.detail["ax_outcomes"]).map(Self.object)
            axDelivered = axDelivered || Self.bool(reply.detail["ax_delivered"]) == true
                || Self.string(reply.detail["ax_outcome"]) == "performed"
                || outcomes.contains { Self.string($0["ax_outcome"]) == "performed" }
            axAttempted = axAttempted || Self.bool(reply.detail["ax_emission_attempted"]) == true
                || outcomes.contains { Self.bool($0["ax_emission_attempted"]) == true }
            guard reply.ok else { break }
            burstContext.actReadRetry = nil
            completed += 1
            if Self.string(reply.detail["verification"]) == MotorVerificationState.satisfied.rawValue {
                visiblyVerified += 1
            }
            if [MotorVerificationState.satisfied, .notRequired].map(\.rawValue).contains(Self.string(reply.detail["verification"]) ?? "") {
                sighted += 1
            }
            if attempt < attempts, pause > 0 {
                let elapsed = max(0, clock.monotonicSeconds() - burstStartedAt)
                let remaining = max(0, Self.maximumActBurstSeconds - elapsed)
                guard remaining > 0 else {
                    runtimeLimited = true
                    break
                }
                await clock.sleep(seconds: min(pause, remaining))
            }
        }
        if let keyBurst, keyBurst.initial != nil, let reply = finalReply,
           emitted > 0 || Self.worldChangedRefusals.contains(Self.string(reply.detail["error"]) ?? "")
               || reply.detail["error"] == .string("front_changed") || reply.detail["error"] == .string("owner_changed_apps")
               || Self.string(reply.detail["error"])?.hasPrefix("scene_changed:") == true,
           !Task.isCancelled, !context.expired,
           Self.string(reply.detail["error"])?.hasPrefix("human_takeover:") != true, reply.detail["error"] != .string(MacControl.personActive),
           context.driver?.allowsEmission(context: context) != false {
            let before = keyBurst.before
            let capture = MacSightCaptureBinding(frameID: UUID().uuidString)
            let after = await sight(part: nil, observed: capture, turn: turn,
                context: context.with(\.observingActResult, true))
            if completed == requested, reply.ok, let expected = keyBurst.expectedText,
               case .seen(let seen) = after, let before, let focus = before.inputFocus, let pid = before.pid,
               seen.isFront, seen.pid == pid, seen.inputFocus == focus, !seen.focusSecure,
               seen.window?.document == before.window?.document, let path = seen.focusPath,
               !Task.isCancelled, !context.expired, context.driver?.allowsEmission(context: context) != false,
               let editor = capture.editorValue(at: path, confirming: expected, context: context), editor.shown,
               editor.native == focus.element {
                insertionVerified = true
            }
            completedObservation(after, before: before, verified: emitted == 0 || insertionVerified || visiblyVerified == completed && reply.ok && completed > 0,
                turn: turn, context: context)
            var detail = reply.detail
            let text: String
            switch after {
            case .seen(let seen):
                detail["observed_after"] = .bool(true)
                let saw = Self.saw(before: before, after: seen)
                detail["saw"] = .string(saw.rawValue)
                if completed == attempts, Self.judgedBySight(&detail, saw: saw).acted { sighted = completed }
                text = " " + Self.sawWords(saw, after: seen, confirmed: insertionVerified || Self.hasMechanicalEvidence(detail)) + "\n" + seen.render
            case .blind(let failure):
                detail["observed_after"] = .bool(false)
                text = "\n" + failure.text
            }
            finalReply = MacFourVerbsReply(ok: reply.ok, text: reply.text + text, detail: detail)
        }
        let release = attention.owned ? await settlementDispatch(action: "attention", body: [
            "mode": .string("stop"), "session": .string(attention.session),
        ], turn: turn, context: context) : nil

        guard let finalReply else {
            return MacFourVerbsReply(
                ok: false,
                text: "The repeated act was cancelled before the first attempt.",
                detail: ["error": .string("cancelled"),
                         "attention_release": release?.toJSON(readContent: context.readContent) ?? .null]
            )
        }
        var detail = finalReply.detail
        if !recordErrors.isEmpty { detail["operation_record_error"] = .string(recordErrors.joined(separator: "; ")) }
        if keys || emitted > 0 { detail["requested_events_emitted"] = .int(emitted) }
        if (emitted > 0 || axDelivered || axAttempted), !finalReply.ok || completed < attempts {
            if detail["execution"] == .string("not_run") { detail.removeValue(forKey: "execution") }
            detail["effects_may_have_occurred"] = .bool(true)
            if detail["effects"] == .string("none") { detail["effects"] = .string("unknown") }
        }
        if axDelivered { detail["ax_delivered"] = .bool(true) }
        if axAttempted { detail["ax_emission_attempted"] = .bool(true) }
        if attention.owned {
            detail["attention_release"] = release?.toJSON(readContent: context.readContent) ?? .object([
                "error": .string("attention_release_unavailable"), "session": .string(attention.session)])
        }
        detail["repeat_requested"] = .int(Int64(requested))
        detail["repeat_requested_input"] = .int(Int64(requestedInput))
        detail["repeat_accepted"] = .int(Int64(accepted))
        detail["repeat_planned"] = .int(Int64(attempts))
        detail["repeat_completed"] = .int(Int64(completed))
        detail["repeat_visibly_verified"] = .int(Int64(visiblyVerified))
        detail["repeat_stopped_early"] = .bool(completed < requested)
        let elapsed = max(0, clock.monotonicSeconds() - burstStartedAt)
        detail["repeat_elapsed_seconds"] = .double(elapsed)
        detail["repeat_runtime_limited"] = .bool(runtimeLimited)
        if let holding { detail["holding"] = .string(holding) }
        if let button { detail["button"] = .string(button) }
        let insertionNote = "The focused editor's complete text matches the insertion from the whole key burst."
        if insertionVerified {
            detail.merge(MacActClosedLoop.ActClassification(status: "acted", note: insertionNote).receipt) { _, new in new }
            detail["repeat_visibly_verified"] = nil
        } else if completed == attempts, visiblyVerified == completed {
            detail["verified"] = .bool(true)
            detail["verification"] = .string(MotorVerificationState.satisfied.rawValue)
            detail["verification_evidence"] = .string("effect_readback_for_every_burst_attempt")
        } else if completed == attempts, sighted == completed {
            detail["status"] = .string("acted")
            detail["verification"] = .string(MotorVerificationState.notRequired.rawValue)
            detail["verified"] = nil
            detail["verification_evidence"] = nil
        } else if finalReply.ok {
            detail["verified"] = .bool(false)
            detail["verification"] = .string(MotorVerificationState.unverified.rawValue)
            detail.removeValue(forKey: "verification_evidence")
        }

        let hardCapNote = accepted < requested
            ? " The \(Self.maximumActRepeats)-attempt safety cap limited this burst before execution."
            : ""
        let durationNote = attempts < accepted
            ? " The 30-second safety bound limited this burst to \(attempts)."
            : ""
        let runtimeNote = runtimeLimited
            ? " The 30-second runtime boundary stopped the burst before another attempt."
            : ""
        let proof: String
        if insertionVerified {
            proof = insertionNote
        } else if context.actAfter != nil, completed == requested {
            proof = ""
        } else if completed == 0 {
            proof = "No attempt completed."
        } else if visiblyVerified == completed {
            proof = "Every completed attempt had effect readback."
        } else if completed == attempts, sighted == completed {
            proof = ""
        } else {
            proof = "\(visiblyVerified) had effect readback; \(completed - visiblyVerified) remained unverified."
        }
        let lead: String
        if completed == attempts {
            lead = "Completed \(completed)/\(requested) requested attempts. \(proof)\(hardCapNote)\(durationNote)\(runtimeNote)"
        } else {
            lead = "Stopped after \(completed)/\(requested) requested attempts. \(proof)\(hardCapNote)\(durationNote)\(runtimeNote)"
        }
        return MacFourVerbsReply(
            ok: finalReply.ok && completed == attempts,
            text: lead + "\n" + finalReply.text,
            detail: detail
        )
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

    private static func withUncertainActionOutcome(_ reply: MacFourVerbsReply) -> MacFourVerbsReply {
        guard outcomeUnknown(reply), reply.detail["error"] != .string("after_predicate_mismatch"),
              reply.detail["error"] != .string("until_not_seen") || !array(reply.detail["unverified_steps"]).isEmpty else { return reply }
        let note = uncertainOutcomeNote
        return MacFourVerbsReply(
            ok: false,
            text: reply.text.hasSuffix(note) ? reply.text : reply.text + "\n" + note,
            detail: reply.detail
        )
    }

    static let uncertainOutcomeNote = "Outcome unknown — inspect the affected app before another action."
    static let worldChangedRefusals: Set<String> = ["window_drifted", "stale_frame", "front_raise_failed", "front_window_changed",
        "needs_front", "window_not_key", "focus_moved", "target_point_obstructed", "unknown_image"]

    public static func establishingWhereInputWentOut(_ reply: MacFourVerbsReply) -> MacFourVerbsReply {
        guard !reply.ok, let code = string(reply.detail["error"]), worldChangedRefusals.contains(code),
              inputLeftTheHand(reply) || bool(reply.detail["ax_delivered"]) == true || bool(reply.detail["ax_emission_attempted"]) == true
        else { return reply }
        return MacFourVerbsReply(ok: false, text: reply.text
            + "\nInput already went out before this stopped, and it was not sent again; establish the current state before acting again.",
            detail: reply.detail)
    }
    public static func inputWentOut(_ reply: MacFourVerbsReply) -> Bool {
        (int(reply.detail["requested_events_emitted"]) ?? 0) > 0 || (int(reply.detail["posted_events"]) ?? 0) > 0
            || bool(reply.detail["ax_delivered"]) == true
    }
    static let maximumActRepeats = 12
    static let maximumActIntervalSeconds = 2.0
    static let maximumActBurstSeconds = 30.0

    struct BurstAttention: Sendable {
        let session: String
        let userSequence: Int64
        let owned: Bool
    }

    enum BurstAttentionStart {
        case success(BurstAttention)
        case failure(String)
    }

    private func beginBurstAttention(turn: Turn, context: MacOperationContext) async -> BurstAttentionStart {
        func lease(from result: MacControlResult, owned: Bool) -> BurstAttention? {
            guard result.ok else { return nil }
            let output = Self.object(result.output)
            let attention = Self.object(output["attention"])
            guard let session = Self.string(attention["session"]),
                  let userSequence = Self.int(attention["user_sequence"]),
                  Self.bool(attention["yield_required"]) != true,
                  Self.bool(attention["refresh_required"]) != true else { return nil }
            return BurstAttention(session: session, userSequence: userSequence, owned: owned)
        }

        do {
            let status = try await host.dispatch(action: "attention", body: ["mode": .string("status")], turn: turn, context: context)
            if Self.bool(Self.object(status.output)["active"]) == true {
                guard let current = lease(from: status, owned: false) else {
                    return .failure(Self.bool(Self.object(Self.object(status.output)["attention"])["yield_required"]) == true
                        ? MacAttentionSessionStore.driverRefusal(context: context)
                        : "The existing attention session needs a fresh observation first.")
                }
                return .success(current)
            }
            let startContext: MacOperationContext
            if let burst = context.keyBurst {
                startContext = context.with(\.attentionSight, { context in
                    let initial = await self.sight(part: nil, turn: turn, context: context)
                    burst.initial = initial
                    return burst.before?.viewID
                })
            } else { startContext = context }
            let started = try await host.dispatch(action: "attention", body: [
                "mode": .string("start"),
                "duration_seconds": .int(Int64(Self.maximumActBurstSeconds)),
            ], turn: turn, context: startContext)
            guard let created = lease(from: started, owned: true) else {
                var cause = Self.bool(Self.object(Self.object(started.output)["attention"])["yield_required"]) == true
                    ? MacAttentionSessionStore.driverRefusal(context: context)
                    : "The Mac's bounded human-takeover observer did not become ready."
                if let session = Self.string(Self.object(started.output)["requested_session"]) {
                    let release = await settlementDispatch(action: "attention", body: ["mode": .string("stop"), "session": .string(session)], turn: turn,
                        context: context)
                    if release?.ok != true { cause += " Attention release failed: " + (release?.error ?? "no settlement result") }
                }
                return .failure(cause)
            }
            return .success(created)
        } catch {
            return .failure("The human-takeover observer refused: \(error).")
        }
    }

    static func addAttention(_ attention: BurstAttention?, to body: inout [String: JSONValue]) {
        guard let attention else { return }
        body["attention_session"] = .string(attention.session)
        body["attention_user_sequence"] = .int(attention.userSequence)
    }
}
