import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Maker.swift` | The agent's own hand on its pane: pane.set moves its controls exactly as the user's moves do (kept, the face drawn again, nothing rebuilt, its reads untouched), each value checked against its control's kind and bounds first, and pane.look's face, levers and words for a drawing apart from every window (its face first drawn again from the answers it holds, nothing read again, so the drawing and the words agree on what is stale), a closed pane that a show brings back refused `pane_closed` with how to bring it back, nothing reopened |

extension ConversationPanes {
    struct Sight: Sendable {
        let id: String
        let face: PartFace
        let levers: [PartFace.Section]
        let title: String
        let words: String
        let glass: GlassLook?
    }

    func move(session: String, id given: String, controls: JSONValue?, checkPresentation: PresentationCheck) async throws -> String {
        guard !session.isEmpty else {
            throw PartCallError(code: "no_conversation", message: "This turn has no conversation of its own, so it holds no pane.")
        }
        try await checkPresentation()
        var pane = try pick(session, given.trimmingCharacters(in: .whitespacesAndNewlines))
        guard case .object(let asked)? = controls, !asked.isEmpty else {
            throw Refused(failure: PartCallError(code: "controls_required",
                message: "controls maps each control's row id to the value it takes, such as {budget: 800}."), path: "args.controls")
        }
        if let failure = pane.failure {
            throw PartCallError(code: "face_failing",
                message: "The pane's face is failing (\(failure)), so it draws no controls to move. Show it again with code that draws.")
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
                    + (rows.isEmpty ? ", which draws none" : "; its controls are " + rows.keys.sorted().joined(separator: ", "))
                    + ". Nothing changed."), path: "args.controls.\(row)")
            }
            guard let fitted = Self.fitted(value, to: control) else {
                throw Refused(failure: PartCallError(code: "bad_value", message: "\(row) " + Self.takes(control) + " Nothing changed."),
                              path: "args.controls.\(row)")
            }
            moved[row] = fitted
        }
        pane.controls.merge(moved) { _, new in new }
        held[pane.key] = pane
        guard let drawn = await recompute(pane.key), let current = held[pane.key] else { throw Self.gone }
        return Self.words(current, drawn)
    }

    func sight(session: String, id given: String) async throws -> Sight {
        guard !session.isEmpty else {
            throw PartCallError(code: "no_conversation", message: "This turn has no conversation of its own, so it holds no pane.")
        }
        let id = given.trimmingCharacters(in: .whitespacesAndNewlines)
        let key: String
        do { key = try pick(session, id).key } catch let absent as PartCallError where absent.code == "no_pane" {
            let closed = await closedPanes(in: session).filter { ($0.face != nil || $0.code != nil) && (id.isEmpty || $0.id == id) }
            guard !closed.isEmpty else { throw absent }
            throw PartCallError(code: "pane_closed", message: (id.isEmpty ? "No pane of yours is open here, so nothing was drawn and nothing reopened. "
                : "\(Self.said(closed[0])) is closed, so nothing was drawn and it was not reopened. ") + Self.returnable(closed))
        }
        await recompute(key)
        guard let pane = held[key] else { throw Self.gone }
        let drawn: PartFace
        do { drawn = try pane.published ?? shown(pane) } catch { throw Self.refusal(error).failure }
        return Sight(id: pane.id, face: drawn, levers: Self.levers(pane), title: pane.title, words: Self.words(pane, drawn), glass: pane.glass)
    }

    static func fitted(_ value: JSONValue, to control: PartFace.Control) -> JSONValue? {
        if control.on != nil { return value.boolValue.map(JSONValue.bool) }
        if let options = control.options {
            guard let chosen = value.stringValue, options.contains(where: { $0.id == chosen }) else { return nil }
            return .string(chosen)
        }
        if control.text != nil { return value.stringValue.map(JSONValue.string) }
        if let number = control.number {
            let amount: Double
            switch value {
            case .int(let whole): amount = Double(whole)
            case .double(let real) where real.isFinite: amount = real
            default: return nil
            }
            if let low = number.min, amount < low { return nil }
            if let high = number.max, amount > high { return nil }
            if let step = number.step, step > 0 {
                let steps = (amount - (number.min ?? 0)) / step
                guard abs(steps - steps.rounded()) <= 1e-9 * Swift.max(1, abs(steps)) else { return nil }
            }
            return .double(amount)
        }
        if control.date != nil {
            guard let text = value.stringValue, (try? Date.ISO8601FormatStyle().parse(text)) != nil else { return nil }
            return .string(text)
        }
        return nil
    }

    static func takes(_ control: PartFace.Control) -> String {
        if control.on != nil { return "is a toggle: it takes true or false." }
        if let options = control.options {
            return "is a choice: it takes one option id of " + options.map(\.id).joined(separator: ", ") + "."
        }
        if control.text != nil { return "is a text field: it takes a string." }
        if let number = control.number {
            var bounds = "is a number"
            if let low = number.min { bounds += " from " + Self.amount(low) }
            if let high = number.max { bounds += " up to " + Self.amount(high) }
            if let step = number.step, step > 0 { bounds += " in steps of " + Self.amount(step) + " from " + Self.amount(number.min ?? 0) }
            return bounds + ": it takes a finite number within that."
        }
        if control.date != nil { return "is a date: it takes an ISO 8601 date-time string." }
        return "is a control no value fits."
    }
}
