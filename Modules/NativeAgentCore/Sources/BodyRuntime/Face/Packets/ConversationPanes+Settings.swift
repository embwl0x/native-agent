import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Settings.swift` | What the user set in a view, carried through every showing of it: the values its open showing holds, the ones saved beside a pane kept until closed, or the piece's own in Make, fitted by id to the controls and form fields the new design draws with them (drawn again until no more fit, so a control one of them reveals takes its own), what no longer fits named with why and fresh; when the new design breaks with them each is tried by itself, and only one it breaks with is left out and named; what the user moved while the show was under way fitted at its commit; and what is set in a piece saved to that piece first, whatever becomes of the view, then a kept view's settings behind its still, one write at a time and the newest only, never a form's values, a secret-named control or text the redactor masks |

extension ConversationPanes {
    struct Settings: Sendable {
        var stand: Set<String> = []
        var fresh: [String: String] = [:]

        var entry: PaneEntry.Settings? {
            guard !stand.isEmpty || !fresh.isEmpty else { return nil }
            return .init(stand: stand.sorted(), fresh: fresh)
        }
    }

    struct Controls {
        var rows: [String: PartFace.Control] = [:]
        var forms: [String: [PartFace.FormField]] = [:]
    }

    private enum Fit {
        case fits(JSONValue), partly(JSONValue, String), misfits(String), absent
    }

    private static let uncontrolled = "the new design has no such control"

    func settingsStanding(_ session: String, _ id: String) -> [String: JSONValue] {
        if let open = current(session, id) { return open.controls }
        let key = PageFaceKey.pane(session, id)
        return keptPanes().first { $0.key == key }?.controls ?? [:]
    }

    func settled(_ given: Pane, first: Projection, given standing: [String: JSONValue]) async throws -> (pane: Pane, settings: Settings) {
        var pane = given.drawing(first), left = standing, settings = Settings(), broke: Set<String> = []
        while true {
            let controls = Self.controls(of: pane)
            var next = pane.controls
            for (id, value) in pane.controls where !broke.contains(id) {
                Self.place(Self.fit(value, to: id, in: controls), as: id, into: &next, settings: &settings)
            }
            for (id, value) in left {
                let fit = Self.fit(value, to: id, in: controls)
                if case .absent = fit { continue }
                left[id] = nil
                Self.place(fit, as: id, into: &next, settings: &settings)
            }
            let moved = Set(next.keys).union(pane.controls.keys).filter { next[$0] != pane.controls[$0] }.sorted()
            guard !moved.isEmpty else { break }
            do { pane = try await drawn(pane, with: next) } catch let failure as PartCallError where failure.code != "cancelled" {
                for id in moved {
                    var one = pane.controls
                    one[id] = next[id]
                    do { pane = try await drawn(pane, with: one) } catch let failure as PartCallError where failure.code != "cancelled" {
                        broke.insert(id)
                        settings.fresh[id] = "the new design breaks with it: " + failure.message
                    }
                }
            }
        }
        for id in left.keys { settings.fresh[id] = Self.uncontrolled }
        settings.stand = Set(pane.controls.keys)
        return (pane, settings)
    }

    private func drawn(_ given: Pane, with controls: [String: JSONValue]) async throws -> Pane {
        var pane = given
        pane.controls = controls
        let projection = try await Self.projected(pane, tools: tools).get()
        if case .failure(let faulted) = PartFace.admitted(projection.face, admitting: true) { throw faulted.failure }
        pane = pane.drawing(projection)
        do { _ = try Self.drawn(pane) } catch { throw Self.refusal(error).failure }
        return pane
    }

    static func follow(_ now: [String: JSONValue], since standing: [String: JSONValue], in pane: inout Pane, settings: inout Settings) {
        let controls = controls(of: pane)
        for (id, value) in now where standing[id] != value {
            place(fit(value, to: id, in: controls), as: id, into: &pane.controls, settings: &settings)
        }
        settings.stand = Set(pane.controls.keys)
    }

    private static func place(_ fit: Fit, as id: String, into values: inout [String: JSONValue], settings: inout Settings) {
        switch fit {
        case .fits(let fitted): values[id] = fitted
        case .partly(let fitted, let why): (values[id], settings.fresh[id]) = (fitted, why)
        case .misfits(let why): (values[id], settings.fresh[id]) = (nil, why)
        case .absent: (values[id], settings.fresh[id]) = (nil, uncontrolled)
        }
    }

    static func controls(of pane: Pane) -> Controls {
        guard let face = try? PartFace.decode(pane.packet.objectValue?["face"] ?? .null) else { return Controls() }
        var controls = Controls()
        for row in face.allRows where row.id != leverRow { if let control = row.control { controls.rows[row.id] = control } }
        for block in face.sections.compactMap(\.block) where block.kind == "form" && block.protected != true { controls.forms[block.key] = block.fields ?? [] }
        return controls
    }

    private static func fit(_ value: JSONValue, to id: String, in controls: Controls) -> Fit {
        if let control = controls.rows[id] { return fitted(value, to: control).map(Fit.fits) ?? .misfits("it " + takes(control, not: value)) }
        guard let fields = controls.forms[id], let values = value.objectValue else { return .absent }
        let stand = values.filter { name, given in
            fields.contains { $0.id == name && $0.issue(for: PartFace.Value(given)) == nil }
        }
        guard stand.count < values.count else { return .fits(value) }
        let lost = values.keys.filter { stand[$0] == nil }.sorted().joined(separator: ", ")
        return stand.isEmpty ? .misfits("none of its fields still fit") : .partly(.object(stand), "these fields of it no longer fit: " + lost)
    }

    static func hands(_ hands: [String: String], on was: [String: JSONValue], still now: [String: JSONValue]) -> [String: String] {
        hands.filter { id, _ in
            guard let before = was[id], let after = now[id] else { return false }
            return same(PartFace.Value(before), PartFace.Value(after))
        }
    }

    static func settingsWords(_ settings: Settings) -> String {
        var words = ""
        if !settings.stand.isEmpty {
            words += "\nWhat was set in it stands: \(settings.stand.sorted().joined(separator: ", ")). pane.set moves one; reset:true shows it with all of them fresh."
        }
        if !settings.fresh.isEmpty {
            let fresh = settings.fresh.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value.trimmingCharacters(in: CharacterSet(charactersIn: ". "))))" }
            words += "\nNot carried over, so fresh: \(fresh.joined(separator: "; "))."
        }
        return words
    }

    static func keepable(_ controls: [String: JSONValue]) -> [String: JSONValue]? {
        let kept = controls.filter { name, value in
            guard value.objectValue == nil, !NativeAgentSecretRedactor.isSecretName(name, use: .scriptInput) else { return false }
            return value.stringValue.map { NativeAgentSecretRedactor.maskFaceText($0) == $0 } ?? true
        }
        return kept.isEmpty ? nil : kept
    }

    func keepSettings(of pane: Pane) {
        guard pane.keeps || pane.piece != nil else { return }
        settingsOwed.insert(pane.key)
        guard savingSettings == nil else { return }
        savingSettings = Task { await saveSettings() }
    }

    private func saveSettings() async {
        while true {
            if let ref = owing.first(where: { $0.value.due })?.key {
                await saveToPiece(ref)
                continue
            }
            guard !settingsOwed.isEmpty else { break }
            await stillsSaved()
            let keys = settingsOwed
            settingsOwed = []
            for key in keys { if let pane = held[key] { remember(pane) } }
        }
        savingSettings = nil
    }
}
