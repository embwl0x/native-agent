import Foundation
import AppKit
import CoreGraphics
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+PhysicalActions.swift` | `MacFourVerbs`: Shared name/image gestures retain focus and capture identity; an image point takes a scroll; a triple_click is three clicks at one point; an image point on the menu bar or a Mission Control thumbnail is admitted beside the window in front, even one Mission Control covers; a point the image's own window still shows (a floating panel over the document) lands there, a window named or not; a point on an item of the Dock is that item, pressed as itself (`MacFourVerbs+Dock.swift`); keys go on while the same window holds the focus and its document, wherever it moves or grows; a click on the menu bar goes when the app in front shows no window |

extension MacFourVerbs {
    struct KeyFocus: Sendable {
        let expected: MacAXWindowIdentity.Focus?
        let window: MacAXWindowIdentity?

        func matches(pid: Int32, typing: Bool, editorAcquired: Bool, context: MacOperationContext) -> Bool {
            guard let live = MacAXWindowIdentity.Focus.read(pid: pid, context: context),
                  live.window != nil || live.element != nil || !typing else { return false }
            let unread = context.seat != nil && (expected?.element == nil || expected?.window != live.window)
            guard editorAcquired ? live.element != nil : live == expected || unread else { return false }
            guard let window else { return context.keyFocus == nil ? live.window == expected?.window : live.window == nil }
            return window.pid == pid && live.window == window.nativeWindow && window.holdsDocument(context: context)
        }
    }

    struct NativeTarget: Sendable {
        let identity: MacAXNativeElementIdentity
        let frame: MacAXFrame
        let role: String
        let label: String?
        let selected: Bool?
    }

    struct PointerAim: Sendable {
        let window: MacAXWindowIdentity?
        let target: NativeTarget?
        let requiresTarget: Bool

        init(window: MacAXWindowIdentity, target: NativeTarget) {
            self.window = window
            self.target = target
            requiresTarget = true
        }

        init() {
            window = nil
            target = nil
            requiresTarget = false
        }

        init(_ sighting: Sighting, _ target: ActTarget?) {
            window = sighting.window
            let path = target?.sourceAXPath
            self.target = path.flatMap { sighting.nativeTargets[$0] }
            requiresTarget = path != nil
        }
    }

    struct PointerPath: Sendable {
        let source: PointerAim
        let start: MacPointerPosition
        let destination: PointerAim?
        let end: MacPointerPosition?
        var landing: Sighting? = nil
        var picture: PictureAim? = nil
    }

    struct PictureAim: Sendable {
        let id: String
        let capture: MacImageCapture
        let start: Int?
        let end: Int?
        var click: MacImageCapture.Click? = nil
    }

    enum PhysicalVerb: String, CaseIterable {
        case hover
        case drag
        case hold
        case key
        case move
        case doubleClick = "double_click"
        case tripleClick = "triple_click"
    }

    static let physicalScrollKinds: Set<String> = [
        "web area", "scroll area", "scroll bar", "table", "outline", "list", "collection",
        "webarea", "scrollarea",
    ]

    private func performKey(_ verb: PhysicalVerb, target: String, seconds: Double?, holding: String?, attention: BurstAttention?,
                            carried: Sighting?, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        if verb == .hold, holding != nil {
            return MacFourVerbsReply(
                ok: false,
                text: "A keyboard hold already keeps its key set down; include all keys in that target instead of a second held-key set.",
                detail: ["error": .string("nested_hold_not_supported")]
            )
        }
        let spec = Self.keySpec(target) ?? target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spec.isEmpty else {
            return MacFourVerbsReply(ok: false, text: "Which key or chord should I use?")
        }
        let before: Sighting?
        let expectedFocus: MacAXWindowIdentity.Focus?
        let sighted: Sighted
        if let held = context.keyBurst?.initial { sighted = held }
        else if let carried { sighted = .seen(carried) }
        else { sighted = await sight(part: nil, turn: turn, context: context) }
        let firstKey = context.keyBurst?.initial == nil
        context.keyBurst?.initial = sighted
        switch sighted {
        case .blind(let reply):
            guard Self.showsNoWindow(reply.detail) else { return reply }
            before = nil
            if firstKey {
                expectedFocus = (context.seat?.pid ?? MacKeyFront.app()?.pid).flatMap { MacAXWindowIdentity.Focus.read(pid: $0, context: context) }
                context.keyBurst?.windowlessFocus = expectedFocus
            } else { expectedFocus = context.keyBurst?.windowlessFocus }
        case .seen(let seen):
            before = seen
            expectedFocus = seen.inputFocus
        }
        var body: [String: JSONValue] = [
            "gesture": .string(verb == .hold ? "hold_key" : "key"),
            "keys": .string(spec),
        ]
        if let seconds { body["seconds"] = .double(seconds) }
        if let holding { body["holding"] = .string(holding) }
        let context = context.with(\.keyFocus, KeyFocus(expected: expectedFocus, window: before?.window))
        return await performHand(
            body: body,
            description: verb == .hold ? "Held \(target)." : "Pressed \(target).",
            attention: attention,
            before: before,
            turn: turn, context: context)
    }

    private enum PointerSight {
        case refused(MacFourVerbsReply)
        case ready(Sighting, reobserved: Bool)
    }

    private func pointerSight(_ verb: PhysicalVerb, target: String, destination: String?, destinationApp: String?,
                              carried: Sighting?, turn: Turn, context: MacOperationContext) async -> PointerSight {
        var before: Sighting
        let needsFreshVisual = carried.map { carried in
            ([target] + (destinationApp == nil ? destination.map { [$0] } ?? [] : [])).contains { name in
                if case .hit(let hit) = Self.resolve(name, among: carried.targets) {
                    return (hit.isSupplemental || hit.physicalOnly) && hit.sourceAXPath == nil
                }
                return false
            }
        } ?? false
        let sighted: Sighted = if let carried, !needsFreshVisual { .seen(carried) }
            else { await sight(part: nil, pid: carried?.pid, turn: turn, context: context) }
        switch sighted {
        case .blind(let reply): return .refused(reply)
        case .seen(let seen): before = seen
        }
        let acquisition = await reacquireSight(for: target, sighting: &before, turn: turn, context: context) {
            if case .none = Self.resolve(target, among: $0) { return true }
            return false
        }
        if let reply = acquisition.reply { return .refused(reply) }
        var reobservedAfterTransientMiss = acquisition.samples > 0
        if !reobservedAfterTransientMiss,
           verb == .drag,
           destinationApp == nil,
           let destination {
            let acquisition = await reacquireSight(for: destination, sighting: &before, turn: turn, context: context) {
                guard case .hit = Self.resolve(target, among: $0),
                      case .none = Self.resolve(destination, among: $0) else { return false }
                return true
            }
            if let reply = acquisition.reply { return .refused(reply) }
            reobservedAfterTransientMiss = acquisition.samples > 0
        }
        return .ready(before, reobserved: reobservedAfterTransientMiss)
    }

    func performPhysical(
        _ verb: PhysicalVerb,
        target: String,
        destination: String?,
        destinationApp: String? = nil,
        seconds: Double?,
        holding: String?,
        button: String?,
        attention: BurstAttention?,
        carried: Sighting? = nil,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        if verb == .key || (verb == .hold && Self.keySpec(target) != nil) {
            return await performKey(verb, target: target, seconds: seconds, holding: holding, attention: attention,
                                    carried: carried, turn: turn, context: context)
        }
        let before: Sighting, reobservedAfterTransientMiss: Bool
        switch await pointerSight(verb, target: target, destination: destination, destinationApp: destinationApp,
                                  carried: carried, turn: turn, context: context) {
        case .refused(let reply): return reply
        case .ready(let seen, let reobserved): before = seen; reobservedAfterTransientMiss = reobserved
        }
        let source: ActTarget
        switch Self.resolve(target, among: before.targets, exactly: ![.hover, .move].contains(verb)) {
        case .hit(let hit): source = hit
        case .none(let nearest):
            return unresolvedPhysical(target, nearest: nearest, screen: before.render)
        case .ambiguous(let candidates):
            return ambiguousPhysical(target, candidates: candidates, in: before)
        }
        guard source.enabled == true else {
            return MacFourVerbsReply(ok: false, text: "\(Self.name(source)) "
                + (source.enabled == false ? "is disabled." : "has no readable enabled state. Read the app again before acting.") + "\n" + before.render)
        }
        guard let sourceFrame = Self.visiblePortion(of: source.frame, within: before.visibleFrame) else {
            return MacFourVerbsReply(
                ok: false,
                text: "I can name \(Self.name(source)), but this screen did not publish a safe physical point for it.\n"
                    + before.render,
                detail: ["error": .string("target_has_no_physical_point")]
            )
        }
        guard let start = Self.safeAimPoint(for: source, in: sourceFrame,
            describedBy: target) else {
            return Self.obstructedPointReply(screen: before.render)
        }
        let spokenSource = Self.spokenName(source, requestedAs: target)
        if verb == .drag, source.secret {
            return MacFourVerbsReply(
                ok: false, text: "I can't drag from a password field. No input was sent.",
                detail: ["error": .string(MacCrossAppDrag.secureCrossingReason)]
            )
        }

        if verb == .drag, let destinationApp, let destination {
            return await performCrossAppDrag(
                source: source,
                spokenSource: spokenSource,
                start: start,
                destination: destination,
                destinationApp: destinationApp,
                seconds: seconds,
                holding: holding,
                button: button,
                attention: attention,
                before: before
            , turn: turn, context: context)
        }

        var end: MacPointerPosition?
        var spokenEnd: String?
        var drop: ActTarget?
        var excluded: [MacAXFrame] = []
        if verb == .drag {
            guard let destination, !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return MacFourVerbsReply(ok: false, text: "Where should I drag \(spokenSource) to?")
            }
            let endTarget: ActTarget
            switch Self.resolve(destination, among: before.targets, exactly: true) {
            case .hit(let hit): endTarget = hit
            case .none(let nearest):
                if let dropped = await performWindowDrop(source: source, spokenSource: spokenSource, start: start, destination: destination,
                    seconds: seconds, holding: holding, button: button, attention: attention, before: before, turn: turn, context: context) {
                    return dropped
                }
                return unresolvedPhysical(destination, nearest: nearest, screen: before.render)
            case .ambiguous(let candidates):
                return ambiguousPhysical(destination, candidates: candidates, in: before)
            }
            if endTarget.secret {
                return MacFourVerbsReply(
                    ok: false,
                    text: MacCrossAppDrag.destinationIsSecureWords(
                        destination: Self.spokenName(endTarget, requestedAs: destination)
                    ),
                    detail: ["error": .string(MacCrossAppDrag.secureCrossingReason)]
                )
            }
            guard let endFrame = Self.visiblePortion(of: endTarget.frame, within: before.visibleFrame) else {
                return MacFourVerbsReply(
                    ok: false,
                    text: "I can name \(Self.name(endTarget)), but it has no safe physical point.\n" + before.render,
                    detail: ["error": .string("destination_has_no_physical_point")]
                )
            }
            guard let point = Self.safeAimPoint(for: endTarget, in: endFrame,
                describedBy: destination) else {
                return Self.obstructedPointReply(screen: before.render)
            }
            end = point
            drop = endTarget
            spokenEnd = Self.spokenName(endTarget, requestedAs: destination)
            excluded = source.excludedFrames + endTarget.excludedFrames
        }
        return await performPointer(
            verb.rawValue, at: start, to: end, saying: spokenSource, destination: spokenEnd,
            before: before, excluding: excluded, seconds: seconds, holding: holding, button: button,
            attention: attention,
            pointerTarget: (verb == .hover || verb == .move) ? target : nil,
            receipt: reobservedAfterTransientMiss ? ["dynamic_reobserved": .bool(true)] : [:],
            afterPart: source.physicalOnly ? "visual surface" : nil,
            sourceAim: PointerAim(before, source), destinationAim: end.map { _ in PointerAim(before, drop) }
        , turn: turn, context: context)
    }

    func performPointer(
        _ gesture: String, at start: MacPointerPosition, to end: MacPointerPosition?,
        saying source: String, destination: String?, before: Sighting, excluding excluded: [MacAXFrame] = [],
        seconds: Double?, holding: String?, button: String?, attention: BurstAttention?,
        pointerTarget: String? = nil, receipt: [String: JSONValue] = [:],
        secrets: [MacAXFrame]? = nil, confirm: Bool = true, pressed: ActTarget? = nil, described: String? = nil,
        picture: PictureAim? = nil, text: String? = nil, afterPart: String? = nil,
        sourceAim: PointerAim? = nil, destinationAim: PointerAim? = nil, landing: Sighting? = nil,
        wheel: (dx: Int64, dy: Int64)? = nil, unverified: String? = nil, endBeyond: Bool = false,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        func refused(_ reply: MacFourVerbsReply) -> MacFourVerbsReply {
            MacFourVerbsReply(ok: false, text: reply.text, detail: reply.detail.merging(receipt) { current, _ in current })
        }
        if let end, !MacRegionAim.pathIsClear(from: start, to: end, excluding: secrets ?? before.targets.filter(\.secret).compactMap(\.frame)) {
            return refused(MacFourVerbsReply(
                ok: false,
                text: MacCrossAppDrag.pathCrossesSecureWords(destinationApp: before.appName ?? "this window"),
                detail: ["error": .string(MacCrossAppDrag.secureCrossingReason)]
            ))
        }
        guard MacRegionAim.pathIsClear(from: start, to: end ?? start, excluding: excluded) else {
            return refused(Self.obstructedPointReply(screen: confirm ? before.render : ""))
        }
        var body: [String: JSONValue] = [
            "gesture": .string(gesture),
            "x": .double(start.x),
            "y": .double(start.y),
        ]
        if let picture { body["image_frame"] = .string(picture.id) }
        if let text { body["text"] = .string(text) }
        if let wheel {
            body["dx"] = .int(wheel.dx)
            body["dy"] = .int(wheel.dy)
        }
        if let end {
            body["to_x"] = .double(end.x)
            body["to_y"] = .double(end.y)
        }
        if gesture == PhysicalVerb.drag.rawValue {
            body["travel_seconds"] = .double(seconds.flatMap { $0 > 0 ? $0 : nil } ?? 0.24)
        } else if let seconds { body["seconds"] = .double(seconds) }
        if let holding { body["holding"] = .string(holding) }
        if let button { body["button"] = .string(button) }
        let right = button == "right"
        let generic = switch gesture {
        case "drag": "\(right ? "Right-dragged" : "Dragged") \(source) to \(destination ?? "there")."
        case "hover": "Hovered over \(source)."
        case "hold": right ? "Held the right button on \(source)." : "Held \(source)."
        case "move": "Moved to \(source)."
        case "double_click": (right ? "Double-right-clicked " : "Double-clicked ") + source + "."
        case "triple_click": "Triple-clicked " + source + "."
        case "click": (right ? "Right-clicked " : "Clicked ") + source + "."
        default: "Used \(source)."
        }
        let description = described ?? generic
        let path = PointerPath(source: sourceAim ?? PointerAim(before, pressed), start: start,
            destination: endBeyond ? nil : end.map { _ in destinationAim ?? PointerAim(before, nil) }, end: end, landing: landing, picture: picture)
        let reply = await performHand(
            body: body,
            description: description,
            unverifiedDescription: unverified,
            attention: attention,
            before: confirm ? before : nil,
            afterPart: afterPart,
            pointerTarget: pointerTarget,
            pressed: pressed,
            confirm: confirm
        , turn: turn, context: context.with(\.pointerPath, path))
        var detail = reply.detail.merging(receipt) { _, new in new }
        if let button { detail["button"] = .string(button) }
        return MacFourVerbsReply(ok: reply.ok, text: reply.text, detail: detail)
    }

    private func performOnChrome(_ verb: String, at start: MacPointerPosition, button: String?, saying source: String, picture: PictureAim,
        attention: BurstAttention?, turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        var body: [String: JSONValue] = ["gesture": .string(verb), "x": .double(start.x), "y": .double(start.y), "image_frame": .string(picture.id)]
        if let button { body["button"] = .string(button) }
        let context = context.with(\.pointerPath, PointerPath(source: PointerAim(), start: start, destination: nil, end: nil, picture: picture))
        let words = verb == "hover" ? "Hovered over " : verb == "double_click" ? "Double-clicked " : button == "right" ? "Right-clicked " : "Clicked "
        let reply = await performHand(body: body, description: words + source + ".", unverifiedDescription: nil, attention: attention,
            before: nil, afterPart: nil, pointerTarget: nil, pressed: nil, confirm: false, turn: turn, context: context)
        var detail = reply.detail
        detail["image"] = .string(picture.id)
        detail["screen_point"] = start.json
        let answer = detail["verified"] == .bool(true) ? detail["status_note"]?.stringValue.map { " " + $0 } ?? "" : ""
        return MacFourVerbsReply(ok: reply.ok, text: reply.text + answer, detail: detail)
    }

    func performAtPlace(
        _ place: MacImagePlace, verb: String, text: String? = nil, direction: ScrollDirection = .down, scrollAmount: Int = 0,
        seconds: Double?, holding: String?, button: String?,
        before carried: Sighting?, attention: BurstAttention?,
        turn: Turn, context: MacOperationContext
    ) async -> MacFourVerbsReply {
        func refused(_ words: String, _ error: String, screen: String? = nil) -> MacFourVerbsReply {
            MacFourVerbsReply(ok: false, text: words + " Nothing was sent." + (screen.map { "\n" + $0 } ?? ""),
                              detail: ["error": .string(error), "requested_events_emitted": .int(0)])
        }
        guard ["click", "type", "scroll"].contains(verb) || PhysicalVerb(rawValue: verb).map({ $0 != .key }) == true,
              (place.to != nil) == (verb == PhysicalVerb.drag.rawValue) else {
            return refused("A point takes click, type, double_click, triple_click, right_click, hover, hold, move or scroll with at:{x,y}, or drag with from:{x,y} and to:{x,y}.",
                           "invalid_point_act")
        }
        if verb == "type", (text ?? "").isEmpty { return refused("Give the text to type at that point.", "missing_text") }
        guard let frame = MacImageFrames.frame(place.image, turn: turn, context: context) else {
            return refused(place.image.map { """
                I don't hold image \($0) (only this session's last few are kept); look again with screen pixels and point into that.
                """ }
                ?? "No image has been handed to me in this session yet; take screen with pixels:true first and point into it.", "unknown_image")
        }
        let geometry = frame.geometry
        let imageEnd = place.to.flatMap { geometry.projectedPoint(imageX: $0.x, imageY: $0.y) }.flatMap { point in
            var count: UInt32 = 0
            return unsafe CGGetDisplaysWithPoint(CGPoint(x: point.x, y: point.y), 0, nil, &count) == .success && count > 0 ? point : nil
        }
        guard let shown = geometry.capture else {
            return refused("That image has no capture identity; look again with pixels:true before pointing.",
                           MacLookFrameStore.ResolveFailure.staleFrame.rawValue)
        }
        let capture = shown.followed()
        let aimed = geometry.screenPoint(imageX: place.at.x, imageY: place.at.y).map { shown.follow($0, to: capture) }
        let aimedEnd = imageEnd.map { shown.follow($0, to: capture) }
        var picture = PictureAim(id: frame.id, capture: capture, start: aimed?.window, end: aimedEnd?.window)
        var pixel: (MacPointerPosition, MacPointerPosition?)? = place.to != nil && aimedEnd == nil ? nil : aimed.map { ($0.point, aimedEnd?.point) }
        let ends = [pixel?.0, pixel?.1].compactMap { $0 }
        if let shown = ends.lazy.compactMap({ point in capture.docked?.first { point.isInside($0.frame) } }).first {
            return await pressDocked(shown, verb: verb, button: button, holding: holding, attention: attention,
                receipt: ["image": .string(frame.id), "screen_point": ends[0].json], turn: turn, context: context)
        }
        if ends.contains(where: MacDockItems.holds) {
            return refused("An item of the Dock is there now and image \(frame.id) did not show it. Look again with pixels:true, "
                + "or name it: app \"Dock\" with its name as target.", "dock_item_unseen")
        }
        if verb == "click", let start = pixel?.0, let click = capture.click(at: start, in: picture.start, context: context) {
            picture.click = click
            pixel = (click.point, nil)
        }
        if let start = pixel?.0, let drift = capture.refusal(at: start, in: picture.start, now: Date(), context: context, click: picture.click) {
            return refused(drift.reason, drift.code)
        }
        func spoken(_ point: MacPointerPosition) -> String { "screen point (\(Int(point.x.rounded())), \(Int(point.y.rounded())))" }
        let before: Sighting
        if let carried { before = carried } else {
            switch await sight(part: nil, turn: turn, context: context) {
            case .blind(let reply):
                guard place.to == nil, ["click", "double_click", "hover"].contains(verb), let start = pixel?.0,
                      Self.showsNoWindow(reply.detail),
                      SystemMacVisualObstructionProbe.onSystemChrome(x: start.x, y: start.y) else { return reply }
                return await performOnChrome(verb, at: start, button: button, saying: spoken(start) + " of " + frame.id,
                    picture: picture, attention: attention, turn: turn, context: context)
            case .seen(let seen): before = seen
            }
        }
        guard let window = before.windowFrame ?? before.visibleFrame else {
            return refused("I can't tell where that window is, so I won't point into it.", "front_window_unknown", screen: before.render)
        }
        guard let (start, end) = pixel, start.isInside(window) || picture.start != nil
                || SystemMacVisualObstructionProbe.onSystemChrome(x: start.x, y: start.y) else {
            if pixel == nil {
                if geometry.screenPoint(imageX: place.at.x, imageY: place.at.y) != nil {
                    return refused("The drag ends off every display.", "point_off_display", screen: before.render)
                }
                return refused("That point is outside image \(frame.id) (\(geometry.pixelWidth)×\(geometry.pixelHeight) px).",
                               "point_outside_image", screen: before.render)
            }
            return refused("""
                A point from image \(frame.id) maps outside the window (\(before.appName ?? "unknown"), \
                \(Int(window.w))×\(Int(window.h)) at \(Int(window.x)),\(Int(window.y))).
                """, "point_outside_front_window", screen: before.render)
        }
        var receipt: [String: JSONValue] = ["image": .string(frame.id), "screen_point": start.json]
        receipt["screen_to"] = end?.json
        let beyond = end.map { !$0.isInside(window) && picture.end == nil } ?? false
        if verb == "scroll" {
            let lines = Int64(scrollAmount == 0 ? 6 : scrollAmount)
            return await performPointer(
                "scroll", at: start, to: nil, saying: spoken(start) + " of " + frame.id, destination: nil,
                before: before, seconds: nil, holding: holding, button: nil, attention: attention, receipt: receipt,
                described: "Scrolled \(direction.rawValue) at \(spoken(start)).",
                picture: picture,
                wheel: (direction == .left ? lines : direction == .right ? -lines : 0, direction == .up ? lines : direction == .down ? -lines : 0),
                unverified: "Tried to scroll \(direction.rawValue) at \(spoken(start)).",
                turn: turn, context: context)
        }
        return await performPointer(
            verb == "type" ? "click_type" : verb, at: start, to: end, saying: spoken(start) + " of " + frame.id, destination: end.map(spoken),
            before: before, seconds: seconds, holding: holding, button: button, attention: attention, receipt: receipt,
            described: verb == "type" ? "Clicked \(spoken(start)) and sent text to the editor that took focus." : nil,
            picture: picture, text: text, endBeyond: beyond
        , turn: turn, context: context)
    }
}
