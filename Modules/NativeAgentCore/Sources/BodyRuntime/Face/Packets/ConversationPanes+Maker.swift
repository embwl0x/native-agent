import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Maker.swift` | The agent's own hand on its pane: pane.set moves its controls exactly as the user's moves do (kept, saved to its piece in Make when it is one, the face drawn again, nothing rebuilt, its reads untouched), each value checked against its control's kind and bounds first, answering that the value stands and whether the view drew with it or broke and why, and pane.look's face, levers and words for a drawing apart from every window (its face first drawn again from the answers it holds, nothing read again, so the drawing and the words agree on what is stale), a closed pane that a show brings back refused `pane_closed` with how to bring it back, nothing reopened |

extension ConversationPanes {
    struct Sight: Sendable {
        let id: String
        let face: PartFace
        let levers: [PartFace.Section]
        let title: String
        let words: String
        let glass: GlassLook?
        let host: ViewHost?
        let revision: String?
        let entry: PaneEntry
    }

    func move(session: String, id given: String, controls: JSONValue?, checkPresentation: PresentationCheck) async throws
        -> (words: String, entry: PaneEntry) {
        guard !session.isEmpty else {
            throw PartCallError(code: "no_conversation", message: "This turn has no conversation of its own, so it holds no pane.")
        }
        let picked = try await pick(session, given.trimmingCharacters(in: .whitespacesAndNewlines))
        try await checkPresentation()
        guard var pane = holding(picked.showing) else { throw Self.replaced }
        guard pane.piece?.follows != false else { throw Self.earlier }
        guard case .object(let asked)? = controls, !asked.isEmpty else {
            throw Refused(failure: PartCallError(code: "controls_required",
                message: "controls maps each control's row id to the value it takes, such as {budget: 800}."), path: "args.controls")
        }
        guard pane.showing.state.live else {
            throw PartCallError(code: "view_settled", message: "The pane \(pane.id) has settled, so its controls no longer move. Show it again to use them.")
        }
        let face: PartFace
        do { face = try Self.drawn(pane) } catch { throw Self.refusal(error).failure }
        var rows: [String: PartFace.Control] = [:]
        for row in face.allRows where row.id != Self.leverRow {
            if let control = row.control { rows[row.id] = control }
        }
        var moved: [String: JSONValue] = [:]
        for (row, value) in asked.sorted(by: { $0.key < $1.key }) {
            guard let control = rows[row] else {
                throw Refused(failure: PartCallError(code: "no_control", message: "\(row) is no control on the pane \(pane.id)"
                    + (rows.isEmpty ? ", which draws none" + (pane.failure.map { " while it is broken (\($0))" } ?? "") : "; its controls are " + rows.keys.sorted().joined(separator: ", "))
                    + ". Nothing changed."), path: "args.controls.\(row)")
            }
            guard let fitted = Self.fitted(value, to: control) else {
                throw Refused(failure: PartCallError(code: "bad_value", message: "\(row) " + Self.takes(control, not: value) + " Nothing changed."),
                              path: "args.controls.\(row)")
            }
            moved[row] = fitted
        }
        pane.controls.merge(moved) { _, new in new }
        pane.moved = moved.keys.sorted().first
        for row in moved.keys { pane.hands[row] = "agent" }
        owe(moved, by: "agent", on: pane.piece?.ref)
        held[pane.key] = pane
        keepSettings(of: pane)
        guard let drawn = await recompute(pane.showing) else { throw Self.gone }
        var unsaved: String?
        for id in moved.keys.sorted() where unsaved == nil { unsaved = await self.unsaved(id, on: pane.piece?.ref) }
        guard let current = holding(pane.showing) else { throw Self.gone }
        return ((current.failure == nil ? "Set, and it drew.\n" : "Set, and it broke.\n") + (unsaved.map { "It is set here but not saved in Make: " + $0 + "\n" } ?? "") + Self.words(current, drawn), Self.entry(current))
    }

    func sight(session: String, id given: String) async throws -> Sight {
        guard !session.isEmpty else {
            throw PartCallError(code: "no_conversation", message: "This turn has no conversation of its own, so it holds no pane.")
        }
        let id = given.trimmingCharacters(in: .whitespacesAndNewlines)
        let showing: Showing
        do { showing = try await pick(session, id).showing } catch let absent as PartCallError where absent.code == "no_pane" {
            let closed = await closedPanes(in: session).filter { $0.canShow && (id.isEmpty || $0.id == id) }
            guard !closed.isEmpty else { throw absent }
            throw PartCallError(code: "pane_closed", message: (id.isEmpty ? "No pane of yours is open here, so nothing was drawn and nothing reopened. "
                : "\(Self.said(closed[0])) is closed, so nothing was drawn and it was not reopened. ") + Self.returnable(closed))
        }
        await recompute(showing)
        guard let pane = holding(showing) else { throw Self.gone }
        let drawn: PartFace
        do { drawn = try pane.published ?? shown(pane) } catch { throw Self.refusal(error).failure }
        return Sight(id: pane.id, face: drawn, levers: Self.levers(pane), title: pane.title,
                     words: Self.words(pane, drawn) + (Self.pointing(pane).map { "\n" + $0 } ?? ""), glass: pane.glass, host: pane.showing.state.host,
                     revision: pane.showing.id, entry: Self.entry(pane))
    }

    static func fitted(_ value: JSONValue, to control: PartFace.Control) -> JSONValue? {
        if control.on != nil { return value.boolValue.map(JSONValue.bool) }
        if let options = control.options {
            guard let chosen = value.stringValue, options.contains(where: { $0.id == chosen }) else { return nil }
            return .string(chosen)
        }
        if control.text != nil { return value.stringValue.map(JSONValue.string) }
        if let number = control.number {
            return Self.finite(value).flatMap { number.takes($0) ? .double($0) : nil }
        }
        if control.date != nil {
            guard let text = value.stringValue, (try? Date.ISO8601FormatStyle().parse(text)) != nil else { return nil }
            return .string(text)
        }
        return nil
    }

    private static func finite(_ value: JSONValue) -> Double? {
        switch value {
        case .int(let whole): Double(whole)
        case .double(let real) where real.isFinite: real
        default: nil
        }
    }

    static func takes(_ control: PartFace.Control, not given: JSONValue) -> String {
        if control.on != nil { return "is a toggle: it takes true or false." }
        if let options = control.options {
            return "is a choice: it takes one option id of " + options.map(\.id).joined(separator: ", ") + "."
        }
        if control.text != nil { return "is a text field: it takes a string." }
        if let number = control.number {
            var bounds = "is a number"
            if let low = number.min { bounds += " from " + Self.amount(low) }
            if let high = number.max { bounds += " up to " + Self.amount(high) }
            let inside = Self.finite(given).map { min(max($0, number.min ?? -.infinity), number.max ?? .infinity) }
            var near = inside.map { [$0] } ?? []
            if let step = number.step, step > 0 {
                let from = number.min ?? 0
                bounds += " in steps of " + Self.amount(step) + " from " + Self.amount(from)
                near = near.flatMap { at in
                    let steps = (at - from) / step
                    return number.takes(at) ? [at] : [steps.rounded(.down), steps.rounded(.up)].map { min(from + $0 * step, number.max ?? .infinity) }
                }
            }
            near = near.filter(number.takes)
            return bounds + (near.isEmpty ? ": it takes a finite number." : ": the nearest it takes is " + near.map(Self.amount).joined(separator: " or ") + ".")
        }
        if control.date != nil { return "is a date: it takes an ISO 8601 date-time string." }
        return "is a control no value fits."
    }
}
