import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacActArgs+Steps.swift` | Decode Mac gestures and ordered steps, including waits with an optional duration |

extension MacActArgs {
    static func decodeSteps(_ raw: JSONValue?, frame: String?) throws(DoorDecodeError) -> [MacActStep] {
        var steps: [MacActStep] = []
        for (index, value) in (raw?.arrayValue ?? []).enumerated() {
            do throws(AutonomyGateError) {
                steps.append(try parseStep(value, index: index, inheriting: frame))
            } catch {
                let message: String
                if case .toolDenied(let reason, _) = error { message = reason } else { message = error.localizedDescription }
                throw DoorDecodeError(path: "$.steps[\(index)]", accepted: "a Mac act step", message: message)
            }
        }
        return steps
    }

    static func waitSeconds(_ steps: [MacActStep]) -> Double {
        steps.reduce(0) { total, step in
            guard step.until != nil else { return total }
            return total + min(step.within ?? MacFourVerbs.stepWaitSeconds, MacFourVerbs.stepWaitLimitSeconds)
        }
    }

    static func scrollDirection(_ raw: JSONValue?) throws(AutonomyGateError) -> String? {
        guard let raw, raw != .null else { return nil }
        guard let value = raw.trimmedString, MacActScrollDirection(rawValue: value) != nil else {
            throw AutonomyGateError.toolDenied(reason: "scroll direction must be up, down, left or right")
        }
        return value
    }

    static func scrollAmount(_ raw: JSONValue?) throws(AutonomyGateError) -> Int? {
        guard let raw, raw != .null else { return nil }
        guard let value = raw.exactIntegerValue, (0...MacScrollEvent.maxLines).contains(value) else {
            throw AutonomyGateError.toolDenied(reason: "scroll_amount is a whole number of lines up to \(MacScrollEvent.maxLines); 0 means default")
        }
        return value
    }

    static func handleVerb(_ verb: String?, button: JSONValue?) -> String? {
        guard let verb else { return nil }
        switch button {
        case nil, .null?, .string("")?, .string("auto")?: return verb
        case .string("left")?: return ["click", "press"].contains(verb) ? verb : nil
        case .string("right")?: return ["click", "press", "right_click"].contains(verb) ? "right_click" : nil
        default: return nil
        }
    }
    static func mouseButton(_ fields: [String: JSONValue]) throws(AutonomyGateError) -> String? {
        let button = fields["button"]?.trimmedString
        if let raw = fields["button"], raw != .null, button == nil {
            throw AutonomyGateError.toolDenied(reason: "act button must be the string auto, left or right")
        }
        return button
    }
    static func typeMode(_ fields: [String: JSONValue]) throws(AutonomyGateError) -> MacTypeMode {
        guard let raw = fields["mode"], raw != .null, raw != .string("") else { return .replace }
        guard case .string(let value) = raw, let mode = MacTypeMode(rawValue: value),
              mode == .replace || fields["verb"] == .string("type") else {
            throw AutonomyGateError.toolDenied(reason: "act mode must be replace (default) or append; append requires type")
        }
        return mode
    }
    static func imagePoint(_ value: JSONValue?) throws(AutonomyGateError) -> MacPointerPosition? {
        guard case .object(let point)? = value else { return nil }
        guard let x = point["x"]?.doubleValue, let y = point["y"]?.doubleValue, let position = MacPointerPosition(x: x, y: y) else {
            throw AutonomyGateError.toolDenied(reason: "a point is {x, y} in pixels of the image it was read from; nothing was run")
        }
        return position
    }
    private static func parseStep(_ raw: JSONValue, index: Int, inheriting frame: String?) throws(AutonomyGateError) -> MacActStep {
        switch raw {
        case .string(let name) where !name.trimmingCharacters(in: .whitespaces).isEmpty:
            return MacActStep(verb: "press", target: name)
        case .object(let rawStep):
            guard ["after", "cleanup"].allSatisfy({ rawStep[$0] == nil || rawStep[$0] == .null }) else {
                throw AutonomyGateError.toolDenied(reason: "Declare after once on the whole act. Cleanup requires a standalone exact type/replace.")
            }
            let until = rawStep["until"]?.trimmedString
            let within = rawStep["within"]?.doubleValue.flatMap { $0.isFinite ? max($0, 0) : nil }
            guard until != nil || [rawStep["until"], rawStep["within"]].allSatisfy({ $0 == nil || $0 == .null }) else {
                throw AutonomyGateError.toolDenied(reason: """
                    Step \(index + 1): until names the text to wait for and cannot be blank, and within goes only beside it. No step ran.
                    """)
            }
            if rawStep["verb"]?.trimmedString?.lowercased() == "wait" {
                guard let until, rawStep.allSatisfy({ ["verb", "until", "within"].contains($0.key) || $0.value == .null }) else {
                    throw AutonomyGateError.toolDenied(reason: """
                        Step \(index + 1) {verb:"wait"} is {verb:"wait", until:"<text>", within?} and nothing else: it waits for that \
                        text on the window. A pause with nothing to see is mac.wait {seconds} after this act. No step ran.
                        """)
                }
                return MacActStep(verb: "wait", target: "", until: until, within: within)
            }
            let mode = try typeMode(rawStep)
            let holding = rawStep["holding"]?.trimmedString
            let button = try mouseButton(rawStep)
            let step = rawStep.filter { $0.value != .string("") && $0.value != .null }
            guard case .string(let rawVerb)? = step["verb"] else { break }
            let verb = step["handle"] == nil ? rawVerb : Self.handleVerb(rawVerb, button: step["button"]) ?? rawVerb
            if let bad = MacFourVerbs.unknownVerb(verb, target: step["target"]?.stringValue ?? "") {
                throw AutonomyGateError.toolDenied(reason: Self.stepRefusal(raw, number: index + 1, unknown: bad.text))
            }
            let at = try imagePoint(step["at"] ?? step["from"])
            var image = frame
            if case .string(let id)? = step["frame_id"] ?? step["image"] { image = id }
            var text: String?
            if case .string(let value)? = step["text"] ?? step["value"], !value.isEmpty { text = value }
            if let rawHandle = step["handle"] {
                guard case .string(let handle) = rawHandle, !handle.isEmpty,
                      ["frame_id", "image"].allSatisfy({ step[$0] == nil || step[$0] == image.map(JSONValue.string) }),
                      MacFourVerbs.selectionVerbs.contains(verb),
                      Self.handleVerb(rawVerb, button: step["button"]) != nil,
                      ["target", "at", "from", "holding"].allSatisfy({ step[$0] == nil }),
                      verb == "scroll" || ["direction", "to", "scroll_amount"].allSatisfy({ step[$0] == nil }) else {
                    throw AutonomyGateError.toolDenied(reason: """
                        A handle step takes one of \(MacFourVerbs.selectionVerbs.joined(separator: ", ")), and for type its text; only scroll \
                        takes direction (or to) and scroll_amount. A name, point, held key or a button other than right (which means \
                        right_click) cannot ride with a handle. No step ran.
                        """)
                }
                let direction = try scrollDirection(step["direction"])
                let toDirection = try scrollDirection(step["to"])
                if let direction, let toDirection, direction != toDirection {
                    throw AutonomyGateError.toolDenied(reason: "A handle scroll step's direction and to must agree. No step ran.")
                }
                return MacActStep(verb: verb, target: "", text: text, mode: mode, handle: handle, frameID: image,
                    direction: direction ?? toDirection, scrollAmount: try scrollAmount(step["scroll_amount"]), until: until, within: within)
            }
            guard ["frame_id", "image"].allSatisfy({ key in
                step[key] == nil || at != nil && step[key] == image.map(JSONValue.string)
            }) else {
                throw AutonomyGateError.toolDenied(reason: "A screen reference requires a handle or an image point; nothing was run")
            }
            let isScroll = MacFourVerbs.isScrollVerb(verb)
            let direction = isScroll ? try scrollDirection(step["direction"]) : nil
            let amount = isScroll ? try scrollAmount(step["scroll_amount"]) : nil
            if let at {
                return MacActStep(verb: verb, target: "", text: text, mode: mode, place: MacImagePlace(image: image, at: at,
                    to: try imagePoint(step["to"])), holding: holding, button: button, direction: direction, scrollAmount: amount,
                    until: until, within: within)
            }
            if step["target"] == nil, verb == "type" || verb == MacActVerb.goToFolder.rawValue, text != nil {
                guard mode == .replace else {
                    throw AutonomyGateError.toolDenied(reason: "append requires a named text target; nothing was run")
                }
                return MacActStep(verb: verb, target: "", text: text, mode: mode, holding: holding, button: button, until: until, within: within)
            }
            if step["target"] == nil, isScroll {
                return MacActStep(verb: verb, target: "", holding: holding, button: button, direction: direction, scrollAmount: amount,
                    until: until, within: within)
            }
            if step["target"] == nil, verb.lowercased() == MacActVerb.dismiss.rawValue {
                return MacActStep(verb: verb, target: "", until: until, within: within)
            }
            guard case .string(let target)? = step["target"]
                    ?? (["key", "press"].contains(verb) ? text.map(JSONValue.string) : nil),
                  !target.trimmingCharacters(in: .whitespaces).isEmpty else { break }
            var to: String?
            if case .string(let destination)? = step["to"] { to = destination }
            return MacActStep(verb: verb, target: target, text: text, mode: mode, to: to, holding: holding, button: button,
                direction: direction, scrollAmount: amount, until: until, within: within)
        default: break
        }
        throw AutonomyGateError.toolDenied(reason: Self.stepRefusal(raw, number: index + 1))
    }

    private static func stepRefusal(_ raw: JSONValue, number: Int, unknown: String? = nil) -> String {
        let forms = "A step is a name (\"9\"), {verb, target, text?}, {verb, handle, frame_id?}, {verb, at:{x,y}}, {verb:\"drag\", from:{x,y}, to:{x,y}} "
            + "or {verb:\"wait\", until:\"<text>\"}; any step may add until. "
            + "No step ran."
        let verbs = "A step's verb is one of \(MacFourVerbs.actionVerbs.joined(separator: ", ")), or wait. No step ran."
        if case .string = raw { return "Step \(number) is an empty name. " + forms }
        guard case .object(let step) = raw else { return "Step \(number) is neither a name nor an object. " + forms }
        guard let verb = step["verb"]?.trimmedString else { return "Step \(number) has no verb. " + forms }
        let shown = "Step \(number) {verb:\"\(verb)\"}"
        if ["sleep", "pause", "delay"].contains(verb.lowercased()) {
            return shown + " is not a step: a step that waits for text is {verb:\"wait\", until:\"<text>\"}, and a pause with nothing "
                + "to see is mac.wait {seconds} after this act. " + verbs
        }
        if let unknown { return "Step \(number): " + unknown }
        if let target = step["target"], target != .null, target.stringValue == nil {
            return shown + ": target is the name as text; for a control from a look give handle and frame_id instead. " + forms
        }
        if ["key", "press"].contains(verb) {
            return shown + " has no key: put the key or chord (return, cmd+s) in target or text. " + forms
        }
        return shown + " has no target: give target (the name as the screen shows it), a handle, or at:{x,y}. " + verbs
    }
}
