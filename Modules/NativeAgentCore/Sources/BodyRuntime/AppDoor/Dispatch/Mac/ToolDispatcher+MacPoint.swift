import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
// Blueprint: | `ToolDispatcher+MacPoint.swift` | `mac.point`: in a turn the user began, ring one control or spot a look found, or one of the app's own controls by name, with a one-line label; nothing is clicked |

extension ToolDispatcher {
    static let pointLabelLimit = 60

    func macPoint(input: [String: JSONValue], turn: Turn, context: MacOperationContext) async -> MacFourVerbsReply {
        func refused(_ words: String, _ code: String) -> MacFourVerbsReply {
            MacFourVerbsReply(ok: false, text: words + " Nothing was ringed or clicked.", detail: ["error": .string(code), "effects": .string("none")])
        }
        guard turn.askedByUser else { return refused("I point only when the user asked me something in this turn.", "point_unasked") }
        if input["clear"] == .bool(true) {
            do { _ = try await PersonOnlyWindows.noteAgentMark(nil) }
            catch { return refused("The ring could not be removed: \(error.localizedDescription).", "mark_unavailable") }
            return MacFourVerbsReply(ok: true, text: "The ring is gone. Nothing was clicked.", detail: ["cleared": .bool(true), "effects": .string("none")])
        }
        let label = input["label"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !label.isEmpty, label.count <= Self.pointLabelLimit, !label.contains(where: \.isNewline) else {
            return refused("A point needs label: one line of at most \(Self.pointLabelLimit) characters to show beside the ring.", "invalid_label")
        }
        let handle = input["handle"]?.trimmedString
        let at = input["at"].flatMap { value -> JSONValue? in value == .null ? nil : value }
        if let spoken = input["own"]?.trimmedString {
            guard input["frame_id"]?.trimmedString == nil, handle == nil, at == nil else {
                return refused("own names one of my own controls by itself; give it without frame_id, handle or at.", "invalid_place")
            }
            return await pointOwn(spoken, label: label)
        }
        guard let frameId = input["frame_id"]?.trimmedString else {
            return refused("A point needs the frame_id of the look that found the place, or own: the name of one of my own controls.",
                           "missing_frame_id")
        }
        let place: MacPointMark.Place
        switch (handle, at) {
        case (let handle?, nil):
            place = .handle(handle)
        case (nil, .object(let at)?):
            guard let x = at["x"]?.doubleValue, let y = at["y"]?.doubleValue, x.isFinite, y.isFinite else {
                return refused("at is {x, y} in pixels of the look's image.", "invalid_point")
            }
            place = .image(x: x, y: y)
        default:
            return refused("Give either handle (a control from a structured look) or at:{x, y} (a spot in its image), not both.", "invalid_place")
        }
        let mark: MacPointMark
        switch await MacPointMark.resolve(place, frameId: frameId, turn: turn, context: context) {
        case .failure(let refusal): return refused(refusal.reason, refusal.code)
        case .success(let resolved): mark = resolved
        }
        let shown: Int
        do {
            shown = try await PersonOnlyWindows.noteAgentMark(MarkPresentation(x: mark.frame.x, y: mark.frame.y, w: mark.frame.w, h: mark.frame.h,
                label: label, name: nil, pid: mark.pid))
        } catch { return refused("The ring could not be drawn: \(error.localizedDescription).", "mark_unavailable") }
        guard shown > 0 else { return refused("No NativeAgent window is open to draw the ring.", "mark_unavailable") }
        let role = mark.role.map { $0.hasPrefix("AX") ? String($0.dropFirst(2)) : $0 } ?? "spot"
        let what = role + (mark.label.map { " \"\($0)\"" } ?? "") + (mark.app.map { " in \($0)" } ?? "")
        let f = mark.frame
        let screen = "(\(Int(f.x.rounded())), \(Int(f.y.rounded()))) \(Int(f.w.rounded()))×\(Int(f.h.rounded()))"
        var ringed: [String: JSONValue] = ["role": .string(role), "label": .string(label),
            "screen": .object(["x": .double(f.x), "y": .double(f.y), "w": .double(f.w), "h": .double(f.h)])]
        ringed["control_label"] = mark.label.map(JSONValue.string)
        ringed["app"] = mark.app.map(JSONValue.string)
        return MacFourVerbsReply(ok: true, text: """
            Ringed the \(what) at screen \(screen), labeled "\(label)". Nothing was clicked. The ring stays until the user clicks, \
            scrolls or switches app, or until I act or point again.
            """, detail: ["ringed": .object(ringed), "effects": .string("none")])
    }

    private func pointOwn(_ spoken: String, label: String) async -> MacFourVerbsReply {
        let names = "Names of my controls: \(OwnControlName.spokenList)."
        let choices = JSONValue.array(OwnControlName.allCases.map { JSONValue.string($0.rawValue) })
        guard let own = OwnControlName(spoken: spoken) else {
            return MacFourVerbsReply(ok: false, text: "No control of mine is named \"\(spoken)\". Nothing was ringed or clicked. \(names)",
                detail: ["error": .string("own_control_unknown"), "names": choices, "effects": .string("none")])
        }
        let shown: Int
        do {
            shown = try await PersonOnlyWindows.noteAgentMark(MarkPresentation(x: 0, y: 0, w: 0, h: 0, label: label, name: nil, pid: nil, own: own))
        } catch {
            return MacFourVerbsReply(ok: false, text: "The ring could not be drawn: \(error.localizedDescription). Nothing was ringed or clicked.",
                detail: ["error": .string("mark_unavailable"), "effects": .string("none")])
        }
        guard shown > 0 else {
            return MacFourVerbsReply(ok: false, text: "No control of mine named \"\(own.rawValue)\" is showing now. Nothing was ringed or clicked. \(names)",
                detail: ["error": .string(OwnControlName.absentCode), "names": choices, "effects": .string("none")])
        }
        return MacFourVerbsReply(ok: true, text: """
            Ringed my own control "\(own.rawValue)", labeled "\(label)". Nothing was clicked. The ring stays until the user clicks, scrolls \
            or switches app, or until I act or point again.
            """, detail: ["ringed": .object(["own": .string(own.rawValue), "label": .string(label)]), "effects": .string("none")])
    }
}
