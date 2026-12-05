import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+CrossAppDrag.swift` | Settle a drag against two checked application anchors |

extension MacFourVerbs {

    func performCrossAppDrag(
        source: ActTarget,
        spokenSource: String,
        start: MacPointerPosition,
        destination: String,
        destinationApp: String,
        seconds: Double?,
        holding: String?,
        button: String?,
        attention: BurstAttention?,
        before: Sighting,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        // Resolve the destination without activation so missing or ambiguous anchors refuse before focus moves.
        let continuation = turn.macContinuation.flatMap { $0.isPending ? $0 : nil }
        func takeoverMismatch() -> MacFourVerbsReply {
            .init(ok: false, text: "The takeover window does not match the drag destination. Nothing was raised or dragged.",
                  detail: ["error": .string("continuation_target_mismatch"), "raised": .bool(false), "requested_events_emitted": .int(0)])
        }
        if let continuation {
            guard let app = continuation.app, let native = continuation.window?.nativeWindow, native == before.window?.nativeWindow,
                  [app.name, app.bundleIdentifier].compactMap({ $0 }).contains(where: {
                $0.caseInsensitiveCompare(destinationApp) == .orderedSame
            }) else { return takeoverMismatch() }
        }
        let anchored: Sighting
        switch await sight(part: nil, app: destinationApp, turn: turn, context: context) {
        case .seen(let seen): anchored = seen
        case .blind(let reply):
            let why = Self.string(reply.detail["message"])
            return MacFourVerbsReply(
                ok: false,
                text: "I can't drop into \(destinationApp). "
                    + (why ?? reply.text)
                    + " I haven't raised anything or sent input.",
                detail: reply.detail
            )
        }
        let destinationAppName = anchored.appName ?? destinationApp
        guard let pid = anchored.pid, let window = anchored.window, window.pid == pid,
              let native = window.nativeWindow, !anchored.frameId.isEmpty else {
            return .init(ok: false, text: "The destination window could not be identified. Nothing was raised or dragged.",
                         detail: ["error": .string("window_identity_unavailable"), "raised": .bool(false), "requested_events_emitted": .int(0)])
        }
        if let continuation, continuation.window?.pid != pid || continuation.window?.nativeWindow != native {
            return takeoverMismatch()
        }

        // Allow a window drop by its own title or app/window name when no interior target answers.
        func resolveDrop(_ targets: [ActTarget]) -> Resolution {
            let resolved = Self.resolve(destination, among: targets)
            guard case .none = resolved,
                  [destinationApp, anchored.appName ?? destinationApp, "window", "front window"].map(Self.normalize)
                      .contains(Self.normalize(destination)),
                  let window = targets.first(where: { $0.kind == "window" }) else { return resolved }
            return .hit(window)
        }
        let endTarget: ActTarget
        let end: MacPointerPosition
        switch crossAppDragDropEnd(source: source, start: start, destination: destination,
            destinationAppName: destinationAppName, anchored: anchored, before: before, resolveDrop: resolveDrop) {
        case .refused(let reply): return reply
        case .resolved(let target, let point):
            endTarget = target
            end = point
        }

        let raise = MacCrossAppDrag.raise(
            destinationApp: destinationAppName,
            destinationIsFront: anchored.isFront
        )
        var raiseDetail: [String: JSONValue] = [
            "cross_app_drag": .bool(true),
            "destination_app": .string(destinationAppName),
            "destination_resolved_without_focus": .bool(true),
            "raise_reason": .string(raise.reason),
        ]
        if let bundle = anchored.bundleIdentifier {
            raiseDetail["destination_app_bundle"] = .string(bundle)
        }
        // Raising can relayout the destination, so rederive the release point after it rather than aim from the earlier resolution.
        var dropPoint = end
        var dropTarget = endTarget
        var anchoredAfterRaise = anchored
        if raise.needed {
            if let refusal = await crossAppDragRaise(start: start, spokenSource: spokenSource,
                destinationAppName: destinationAppName, anchored: anchored, pid: pid, raise: raise, raiseDetail: raiseDetail,
                turn: turn, context: context) {
                return refusal
            }
            switch await crossAppDragReread(source: source, start: start, spokenSource: spokenSource, destination: destination,
                destinationAppName: destinationAppName, window: window, before: before, raiseDetail: raiseDetail, resolveDrop: resolveDrop,
                turn: turn, context: context) {
            case .refused(let reply): return reply
            case .reread(let reread, let rereadTarget, let rereadPoint):
                anchoredAfterRaise = reread
                dropTarget = rereadTarget
                dropPoint = rereadPoint
                raiseDetail["reread_after_raise"] = .bool(true)
            }
        }
        raiseDetail["raised"] = .bool(raise.needed)
        if raise.needed { raiseDetail["raised_app"] = .string(destinationAppName) }

        let spokenDestination = Self.spokenName(dropTarget, requestedAs: destination)
        let description = "\(button == "right" ? "Right-dragged" : "Dragged") \(spokenSource) "
            + "into \(destinationAppName) — onto \(spokenDestination). \(raise.words)"
        // Compare against destination sight after any raise so window-order noise cannot verify a drop. The destination must retain the foreground during
        // emission; a third app taking it stops the drag.
        let dragFront = raise.needed ? anchoredAfterRaise.pid : context.requiredFrontPid ?? before.pid
        if raise.needed, dragFront == nil {
            return MacFourVerbsReply(
                ok: false,
                text: "I can't tell which process \(destinationAppName) is after bringing it forward, so I didn't drag.",
                detail: raiseDetail.merging(["raised": .bool(true), "error": .string("front_unknown")]) { current, _ in current }
            )
        }
        return await context.holding(\.requiredFrontPid, dragFront) { context in
            await performPointer(
                PhysicalVerb.drag.rawValue, at: start, to: dropPoint, saying: spokenSource, destination: spokenDestination,
                before: anchoredAfterRaise,
                excluding: source.excludedFrames + dropTarget.excludedFrames + before.obstructions,
                seconds: seconds, holding: holding, button: button, attention: attention,
                physicalOnly: dropTarget.physicalOnly, receipt: raiseDetail,
                secrets: (before.targets + anchoredAfterRaise.targets).filter(\.secret).compactMap(\.frame),
                described: description
            , turn: turn, context: context)
        }
    }

    private enum CrossAppDropEnd {
        case refused(MacFourVerbsReply)
        case resolved(ActTarget, MacPointerPosition)
    }

    private func crossAppDragDropEnd(
        source: ActTarget, start: MacPointerPosition, destination: String, destinationAppName: String,
        anchored: Sighting, before: Sighting, resolveDrop: ([ActTarget]) -> Resolution
    ) -> CrossAppDropEnd {
        // Use `MacCrossAppDrag`'s bounded refusals; disclosing `anchored.render` would expose the background window.
        let endTarget: ActTarget
        switch resolveDrop(anchored.targets) {
        case .hit(let hit): endTarget = hit
        case .none(let nearest):
            return .refused(MacFourVerbsReply(
                ok: false,
                text: MacCrossAppDrag.unresolvedDestinationWords(
                    destination, in: destinationAppName, nearest: nearest
                ),
                detail: [
                    "error": .string(MacCrossAppDrag.unresolvedDestinationReason),
                    "destination_app": .string(destinationAppName),
                ]
            ))
        case .ambiguous(let candidates):
            return .refused(MacFourVerbsReply(
                ok: false,
                text: MacCrossAppDrag.ambiguousDestinationWords(
                    destination, in: destinationAppName,
                    candidates: candidates.map(Self.recoveryName)
                ),
                detail: [
                    "error": .string(MacCrossAppDrag.ambiguousDestinationReason),
                    "destination_app": .string(destinationAppName),
                ]
            ))
        }
        guard let endFrame = Self.visiblePortion(of: endTarget.frame, within: anchored.visibleFrame) else {
            return .refused(MacFourVerbsReply(
                ok: false,
                text: MacCrossAppDrag.destinationNoPointWords(
                    Self.spokenName(endTarget, requestedAs: destination), in: destinationAppName
                ),
                detail: [
                    "error": .string(MacCrossAppDrag.destinationNoPointReason),
                    "destination_app": .string(destinationAppName),
                ]
            ))
        }
        guard let end = Self.safeAimPoint(for: endTarget, in: endFrame,
            describedBy: destination) else {
            return .refused(MacFourVerbsReply(
                ok: false,
                text: MacCrossAppDrag.destinationObstructedWords(in: destinationAppName),
                detail: [
                    "error": .string(MacCrossAppDrag.destinationObstructedReason),
                    "destination_app": .string(destinationAppName),
                ]
            ))
        }

        // A drag can spring-load a credential box it crosses; check both endpoints and the full path before raising.
        if endTarget.secret {
            return .refused(MacFourVerbsReply(
                ok: false,
                text: MacCrossAppDrag.destinationIsSecureWords(
                    destination: Self.spokenName(endTarget, requestedAs: destination)
                ),
                detail: ["error": .string(MacCrossAppDrag.secureCrossingReason)]
            ))
        }
        let secureFrames = (before.targets + anchored.targets)
            .filter(\.secret)
            .compactMap(\.frame)
        guard MacRegionAim.pathIsClear(from: start, to: end, excluding: secureFrames) else {
            return .refused(MacFourVerbsReply(
                ok: false,
                text: MacCrossAppDrag.pathCrossesSecureWords(destinationApp: destinationAppName),
                detail: ["error": .string(MacCrossAppDrag.secureCrossingReason)]
            ))
        }
        guard MacRegionAim.pathIsClear(from: start, to: end,
            excluding: source.excludedFrames + endTarget.excludedFrames) else {
            return .refused(MacFourVerbsReply(
                ok: false,
                text: MacCrossAppDrag.destinationObstructedWords(in: destinationAppName),
                detail: [
                    "error": .string(MacCrossAppDrag.destinationObstructedReason),
                    "destination_app": .string(destinationAppName),
                ]
            ))
        }
        return .resolved(endTarget, end)
    }

    private func crossAppDragRaise(
        start: MacPointerPosition, spokenSource: String, destinationAppName: String, anchored: Sighting, pid: Int32,
        raise: MacCrossAppDrag.Raise, raiseDetail: [String: JSONValue], turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply? {
        guard context.foregroundRequested else {
            return MacFourVerbsReply(
                ok: false,
                text: "I need the screen because the drop needs \(destinationAppName) in front. Nothing was raised or dragged. "
                    + "Only use front:true when the task explicitly asks to bring it forward.",
                detail: raiseDetail.merging([
                    "error": .string("needs_front"), "status": .string("needs_front"),
                    "needs_front_reason": .string(raise.reason),
                    "raised": .bool(false), "owner_front_changed": .bool(false), "requested_events_emitted": .int(0),
                ]) { _, new in new }
            )
        }
        // Check the window's own frame: its title bar or blank areas can cover the source without publishing a target.
        guard !MacCrossAppDrag.raiseWouldCoverSource(
            start,
            destinationBounds: MacCrossAppDrag.coverageBounds(
                windowFrame: anchored.windowFrame,
                targetFrames: anchored.targets.compactMap(\.frame)
            )
        ) else {
            return MacFourVerbsReply(
                ok: false,
                text: MacCrossAppDrag.coveredSourceWords(
                    source: spokenSource, destinationApp: destinationAppName
                ),
                detail: raiseDetail.merging([
                    "raised": .bool(false),
                    "error": .string(MacCrossAppDrag.coveredSourceReason), "requested_events_emitted": .int(0),
                ]) { current, _ in current }
            )
        }
        let focused: MacControlResult
        do {
            focused = try await host.dispatch(
                action: "focus_app",
                body: ["pid": .int(Int64(pid)), "frame_id": .string(anchored.frameId)]
            , turn: turn, context: context)
        } catch {
            let unknown = Self.unknownActionReply(error, operation: "bringing \(destinationAppName) forward", app: destinationAppName)
            var detail = unknown.detail.merging(raiseDetail) { current, _ in current }
            detail["error"] = .string(MacCrossAppDrag.raiseFailedReason)
            detail["requested_events_emitted"] = .int(0)
            if detail["effects"] == .string("none") { detail["raised"] = .bool(false) }
            return MacFourVerbsReply(ok: false, text: unknown.text + " The drag did not start.", detail: detail)
        }
        guard focused.ok else {
            var detail = Self.operationDetail(focused, app: destinationAppName).merging(raiseDetail) { _, new in new }
            let output = Self.object(focused.output)
            let diagnostic = output["diagnostic"]?.stringValue.map { MacScreenViewTextRedaction.redactedLegendString($0, valueChars: 400) }
            detail["raise_diagnostic"] = diagnostic
            if let cause = detail["ax_cause"]?.stringValue { detail["ax_cause"] = MacScreenViewTextRedaction.redactedLegendString(cause, valueChars: 400) }
            detail["requested_events_emitted"] = .int(0)
            detail["error"] = .string(MacCrossAppDrag.raiseFailedReason)
            if output["ax_outcome"] == .string(MacAXActOutcome.performed.rawValue)
                || (detail["status"] == .string("yielded_to_user") && output["activated"] == .bool(true)) {
                detail["raised"] = .bool(true)
                detail["raised_app"] = .string(destinationAppName)
                return MacFourVerbsReply(ok: false,
                    text: "\(destinationAppName) came forward. The exact destination could not be held for the drag.", detail: detail)
            }
            let effects = detail["effects"]
            let unverifiedCancellation = focused.operationState == .cancelAcknowledged
                && focused.verification != .notRequired && effects == nil
            if effects == .string("unknown") || detail["status"] == .string("outcome_unknown")
                || detail["status"] == .string("timed_out") || focused.operationState == .outcomeUnknown
                || focused.operationState == .timedOut || unverifiedCancellation || detail["ax_emission_attempted"] == .bool(true) {
                detail["outcome_unknown"] = .bool(true)
                return MacFourVerbsReply(ok: false,
                    text: "The raise of \(destinationAppName) is unverified." + (diagnostic?.stringValue.map { " " + $0 } ?? "") + " The drag did not start.",
                    detail: detail)
            }
            detail["raised"] = .bool(false)
            return MacFourVerbsReply(ok: false, text: MacCrossAppDrag.raiseFailedWords(destinationAppName, because: focused.error), detail: detail)
        }
        return nil
    }

    private enum CrossAppRaisedDrop {
        case refused(MacFourVerbsReply)
        case reread(Sighting, ActTarget, MacPointerPosition)
    }

    private func crossAppDragReread(
        source: ActTarget, start: MacPointerPosition, spokenSource: String, destination: String, destinationAppName: String, window: MacAXWindowIdentity,
        before: Sighting, raiseDetail: [String: JSONValue], resolveDrop: ([ActTarget]) -> Resolution,
        turn: Turn, context: MacOperationContext
    ) async -> CrossAppRaisedDrop {
        // Raising can change layout; reread once, resolve the endpoint and recheck coverage before mouse-down. A refusal after focus moved must say so.
        func raisedRefusal(text: String, error: String, rereadError: JSONValue? = nil) -> MacFourVerbsReply {
            var detail: [String: JSONValue] = [
                "raised": .bool(true), "raised_app": .string(destinationAppName),
                "requested_events_emitted": .int(0),
                "reread_after_raise": .bool(true), "error": .string(error),
            ]
            detail["reread_error"] = rereadError
            return MacFourVerbsReply(ok: false, text: text, detail: raiseDetail.merging(detail) { current, _ in current })
        }
        func movedRefusal(rereadError: JSONValue? = nil) -> MacFourVerbsReply {
            raisedRefusal(text: MacCrossAppDrag.destinationMovedWords(destination, in: destinationAppName),
                          error: MacCrossAppDrag.destinationMovedReason, rereadError: rereadError)
        }
        if let sourceApp = before.appName, let held = source.frame {
            guard case .seen(let again) = await sight(part: nil, app: sourceApp, turn: turn, context: context), again.pid == before.pid,
                  again.targets.contains(where: { $0.kind == source.kind && $0.frame == held }) else {
                return .refused(raisedRefusal(
                    text: "\(spokenSource) moved when \(destinationAppName) came forward, so I didn't drag. Look again and drag from where it is now.",
                    error: "source_moved_after_raise"))
            }
        }
        let reread: Sighting
        switch await sight(part: nil, app: destinationAppName, turn: turn, context: context) {
        case .seen(let seen): reread = seen
        case .blind(let reply):
            return .refused(movedRefusal(rereadError: reply.detail["error"] ?? .string("look_failed")))
        }

        guard reread.pid == window.pid, let native = window.nativeWindow, reread.window?.nativeWindow == native,
              reread.window?.document == window.document, case .hit(let rereadTarget) = resolveDrop(reread.targets) else {
            return .refused(movedRefusal())
        }
        guard let rereadFrame = Self.visiblePortion(
            of: rereadTarget.frame, within: reread.visibleFrame
        ) else { return .refused(movedRefusal()) }
        guard let rereadPoint = Self.safeAimPoint(
            for: rereadTarget, in: rereadFrame,
            describedBy: destination
        ) else { return .refused(movedRefusal()) }

        // Recheck real window coverage after raising; otherwise mouse-down could hit the newly foreground destination instead of the source.
        guard !MacCrossAppDrag.raiseWouldCoverSource(
            start,
            destinationBounds: MacCrossAppDrag.coverageBounds(
                windowFrame: reread.windowFrame,
                targetFrames: reread.targets.compactMap(\.frame)
            )
        ) else {
            return .refused(raisedRefusal(
                text: MacCrossAppDrag.coveredSourceAfterRaiseWords(source: spokenSource, destinationApp: destinationAppName),
                error: MacCrossAppDrag.coveredSourceAfterRaiseReason))
        }

        // The secure boundary is re-drawn on the line that will actually be travelled: a raise can bring a password field onto it.
        let rereadSecureFrames = (before.targets + reread.targets)
            .filter(\.secret)
            .compactMap(\.frame)
        if rereadTarget.secret {
            return .refused(raisedRefusal(
                text: MacCrossAppDrag.destinationIsSecureWords(
                    destination: Self.spokenName(rereadTarget, requestedAs: destination), raised: destinationAppName
                ),
                error: MacCrossAppDrag.secureCrossingReason))
        }
        guard MacRegionAim.pathIsClear(
            from: start, to: rereadPoint, excluding: rereadSecureFrames
        ) else {
            return .refused(raisedRefusal(
                text: MacCrossAppDrag.pathCrossesSecureWords(destinationApp: destinationAppName, raised: destinationAppName),
                error: MacCrossAppDrag.secureCrossingReason))
        }
        return .reread(reread, rereadTarget, rereadPoint)
    }
}
