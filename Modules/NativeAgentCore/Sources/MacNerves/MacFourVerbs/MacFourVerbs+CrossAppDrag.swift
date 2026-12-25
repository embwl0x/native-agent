import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+CrossAppDrag.swift` | Settle a drag against two checked window anchors: another app's window, or another named window of the same app; a drop on a window lands on its open ground, never on an item in it, and where the user's windows leave it open when they do; the look after a drop into another app reads that app |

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
        let continuation = turn.macContinuation.flatMap { $0.isPending ? $0 : nil }
        func takeoverMismatch() -> MacFourVerbsReply {
            .init(ok: false, text: "The takeover window does not match the drag destination. Nothing was dragged.",
                  detail: ["error": .string("continuation_target_mismatch"), "requested_events_emitted": .int(0)])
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
                    + " I haven't sent input.",
                detail: reply.detail
            )
        }
        let destinationAppName = anchored.appName ?? destinationApp
        guard let pid = anchored.pid, let window = anchored.window, window.pid == pid,
              let native = window.nativeWindow, !anchored.frameId.isEmpty else {
            return .init(ok: false, text: "The destination window could not be identified. Nothing was dragged.",
                         detail: ["error": .string("window_identity_unavailable"), "requested_events_emitted": .int(0)])
        }
        if let continuation, continuation.window?.pid != pid || continuation.window?.nativeWindow != native {
            return takeoverMismatch()
        }

        func resolveDrop(_ targets: [ActTarget]) -> Resolution {
            let resolved = Self.resolve(destination, among: targets, exactly: true)
            guard case .none = resolved,
                  [destinationApp, anchored.appName ?? destinationApp, "window", "front window"].map(Self.normalize)
                      .contains(Self.normalize(destination)),
                  let window = targets.first(where: { $0.kind == "window" }) else { return resolved }
            return .hit(window)
        }
        if anchored.pid == before.pid, case .none = resolveDrop(anchored.targets),
           let dropped = await performWindowDrop(source: source, spokenSource: spokenSource, start: start, destination: destination,
               seconds: seconds, holding: holding, button: button, attention: attention, before: before, turn: turn, context: context) {
            return dropped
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

        var receipt: [String: JSONValue] = ["cross_app_drag": .bool(true), "destination_app": .string(destinationAppName)]
        if let bundle = anchored.bundleIdentifier { receipt["destination_app_bundle"] = .string(bundle) }
        let spokenDestination = Self.spokenName(endTarget, requestedAs: destination)
        return await performPointer(
            PhysicalVerb.drag.rawValue, at: start, to: end, saying: spokenSource, destination: spokenDestination,
            before: before, excluding: source.excludedFrames + endTarget.excludedFrames,
            seconds: seconds, holding: holding, button: button, attention: attention, receipt: receipt,
            secrets: (before.targets + anchored.targets).filter(\.secret).compactMap(\.frame),
            described: "\(button == "right" ? "Right-dragged" : "Dragged") \(spokenSource) into \(destinationAppName), onto \(spokenDestination).",
            sourceAim: PointerAim(before, source), destinationAim: PointerAim(anchored, endTarget), landing: anchored,
            turn: turn, context: context)
    }

    func performWindowDrop(
        source: ActTarget, spokenSource: String, start: MacPointerPosition, destination: String,
        seconds: Double?, holding: String?, button: String?, attention: BurstAttention?, before: Sighting,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply? {
        guard let pid = before.pid, let sourceWindow = before.window?.nativeWindow else { return nil }
        let dropped: Sighting
        switch await sight(part: nil, pid: pid, window: destination, turn: turn, context: context) {
        case .seen(let seen): dropped = seen
        case .blind(let reply): return ["window_not_found", "window_minimized", "window_other_space"].contains(Self.string(reply.detail["error"]) ?? "") ? nil : reply
        }
        guard dropped.pid == pid, let window = dropped.window, window.pid == pid, let native = window.nativeWindow,
              native != sourceWindow else { return nil }
        let dropTarget: ActTarget
        let dropPoint: MacPointerPosition
        switch crossAppDragDropEnd(source: source, start: start, destination: destination,
            destinationAppName: dropped.appName ?? before.appName ?? "this app", anchored: dropped, before: before,
            resolveDrop: { targets -> Resolution in
                if let published = targets.first(where: { $0.kind == "window" }) { return .hit(published) }
                guard let frame = dropped.visibleFrame ?? dropped.windowFrame else { return .none(nearest: []) }
                return .hit(ActTarget(handle: "", label: window.title ?? destination, kind: "window", ordinal: nil,
                    enabled: true, frame: frame, regionOnly: true)) }) {
        case .refused(let reply): return reply
        case .resolved(let target, let point):
            dropTarget = target
            dropPoint = point
        }
        return await performPointer(
            PhysicalVerb.drag.rawValue, at: start, to: dropPoint, saying: spokenSource,
            destination: Self.spokenName(dropTarget, requestedAs: destination), before: before,
            excluding: source.excludedFrames + dropTarget.excludedFrames,
            seconds: seconds, holding: holding, button: button, attention: attention,
            secrets: (before.targets + dropped.targets).filter(\.secret).compactMap(\.frame),
            sourceAim: PointerAim(before, source), destinationAim: PointerAim(dropped, dropTarget)
        , turn: turn, context: context)
    }

    static func openGround(of window: ActTarget, in frame: MacAXFrame, among targets: [ActTarget],
                           under covering: [MacAXFrame] = []) -> MacPointerPosition? {
        guard let center = MacPointerPosition(x: frame.x + frame.w / 2, y: frame.y + frame.h / 2) else { return nil }
        let items = targets.compactMap(\.frame).filter { item in
            item.w > 0 && item.h > 0 && item.w * item.h < frame.w * frame.h / 4
                && item.x < frame.x + frame.w && item.x + item.w > frame.x && item.y < frame.y + frame.h && item.y + item.h > frame.y
        }
        func distance(_ item: MacAXFrame) -> Double { hypot(item.x + item.w / 2 - center.x, item.y + item.h / 2 - center.y) }
        let nearest = items.sorted { distance($0) < distance($1) }.prefix(max(0, 64 - window.excludedFrames.count - covering.count))
        guard let point = MacRegionAim.point(in: frame, preferred: center, excluding: window.excludedFrames + covering + nearest,
                                             allowAlternate: true),
              !items.contains(where: { point.isInside($0) }) else { return nil }
        return point
    }

    private enum CrossAppDropEnd {
        case refused(MacFourVerbsReply)
        case resolved(ActTarget, MacPointerPosition)
    }

    private func crossAppDragDropEnd(
        source: ActTarget, start: MacPointerPosition, destination: String, destinationAppName: String,
        anchored: Sighting, before: Sighting, resolveDrop: ([ActTarget]) -> Resolution
    ) -> CrossAppDropEnd {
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
        let screen = SystemMacVisualObstructionProbe.windows(own: true)
        let above = screen.prefix { !($0.ownerPID == anchored.pid && MacAXWindowIdentity.rectsMatch(anchored.windowFrame, $0.frame)) }
        let covering = above.count < screen.count ? above.filter { $0.layer == 0 }.map(\.frame) : []
        guard let end = endTarget.kind == "window"
            ? Self.openGround(of: endTarget, in: endFrame, among: anchored.targets, under: covering)
                ?? Self.openGround(of: endTarget, in: endFrame, among: anchored.targets)
            : Self.safeAimPoint(for: endTarget, in: endFrame, describedBy: destination) else {
            return .refused(MacFourVerbsReply(
                ok: false,
                text: MacCrossAppDrag.destinationObstructedWords(in: destinationAppName),
                detail: [
                    "error": .string(MacCrossAppDrag.destinationObstructedReason),
                    "destination_app": .string(destinationAppName),
                ]
            ))
        }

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
}
