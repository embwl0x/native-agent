import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFaces+Acts.swift` | Drawn-call admission: a tap's call runs while its row still offers that call (an ask's `page.ask` matched to the face as shown), protected entry, inverse receipts and effect reconciliation |

extension PartFaces {
    public typealias Run = @Sendable (_ call: PartFace.Call, _ tap: Tap) async throws -> FaceActOutcome
    public struct Tap: Sendable, Equatable {
        public let page: String
        public let row: String
        public let action: String
        public let door: String
        public let device: String?
        public let chat: String?
        public let decided: Bool
        public let renderer: UUID?
        public let inHand: InHand?
        public let shown: ShownRequest?
        public let showing: String?
        public let formRevision: String?
        public func checkFormRevision(_ current: String?) throws {
            guard current == formRevision else {
                throw PartCallError(code: "form_conflict", message: "This form changed while it was being edited. Keep your draft and read its current values.")
            }
        }
        public init(page: String, row: String, action: String, door: String, device: String?, chat: String?, decided: Bool, renderer: UUID? = nil,
                    inHand: InHand? = nil, shown: ShownRequest? = nil, showing: String? = nil, formRevision: String? = nil) {
            self.page = page; self.row = row; self.action = action; self.door = door; self.device = device; self.chat = chat
            self.decided = decided
            self.renderer = renderer
            self.inHand = inHand
            self.shown = shown
            self.showing = showing
            self.formRevision = formRevision
        }
    }
    struct UndoKey: Hashable {
        let page: String; let row: String; let door: String; let device: String?; let renderer: UUID?
    }
    struct Inverse {
        let operation: UUID
        let call: PartFace.Call
        let tap: Tap
        let part: String
        let version: String?
    }

    public func saveKeyringForm(page id: String, row: String, action: String, revision: String?,
                                expecting: PartFace.Call, secret: String) async throws -> FaceActOutcome {
        let (name, field) = try await keyringField(page: id, row: row, action: action, revision: revision, expecting: expecting)
        guard !secret.isEmpty else { throw PartCallError(code: "secret_required", message: "Enter a secret.") }
        let existing = try Keyring.entry(name)
        if existing?.value != secret {
            if let existing, !existing.hosts.isEmpty || !existing.programs.isEmpty {
                throw PartCallError(code: "secret_has_destinations",
                    message: "Secret \(name) has granted destinations. Replace it on its key card (card.request with replace: true).")
            }
            var entry = existing ?? Keyring.Entry(value: secret, hosts: [], programs: [], renewal: nil, at: Date())
            entry.value = secret
            entry.renewal = nil
            entry.account = nil
            entry.signIn = nil
            entry.at = Date()
            try Keyring.save(name, entry)
        }
        await reproject(page: id)
        return .init(words: "Secret saved in Keychain.", effects: .known, accepted: true, committed: [.init(id: field)])
    }

    public func readKeyringForm(_ request: PageActRequest, secret: String) async throws -> [FaceCommittedField]? {
        guard let call = request.expectedCall else { throw PartCallError(code: "drawn_call_missing", message: "Read the protected form again.") }
        let (name, field) = try await keyringField(page: request.page, row: request.row, action: request.action,
            revision: request.expectedRevision, expecting: call)
        guard try Keyring.entry(name)?.value == secret else { return nil }
        return [.init(id: field)]
    }

    private func keyringField(page id: String, row: String, action: String, revision: String?,
                              expecting: PartFace.Call) async throws -> (String, String) {
        guard let snapshot = await refresh(page: id) else {
            throw PartCallError(code: "page_unavailable", message: "Read this page before entering its secret.")
        }
        if let error = snapshot.error { throw error }
        guard let form = snapshot.drawnFace?.sections.compactMap(\.block).first(where: { $0.key == row }),
              form.kind == "form", form.protected == true, form.doors == ["mac"], form.revision == revision,
              let receiver = form.receiver, receiver.hasPrefix("keyring:"),
              let submit = form.submit?.first(where: { $0.id == action }), submit.unavailable == nil,
              expecting.matches(submit.call), expecting.action == receiver, expecting.args.isEmpty else {
            throw PartCallError(code: "stale_secret_form", message: "This protected form changed. Keep the entry and read its current page.")
        }
        let name = String(receiver.dropFirst("keyring:".count))
        guard Keyring.validName(name), let fields = form.fields, fields.count == 1,
              let field = fields.first, field.kind == "secret", field.value == nil else {
            throw PartCallError(code: "invalid_secret_form", message: "A keyring form names one secret field and a valid keyring name.")
        }
        return (name, field.id)
    }

    public func act(page id: String, row: String, action: String, value: String? = nil, values: [String: PartFace.Value]? = nil,
                    formRevision: String? = nil, door: String, device: String? = nil,
                    chat: String? = nil, expecting: PartFace.Call? = nil, renderer: UUID? = nil) async throws -> String? {
        let outcome = try await actOutcome(page: id, row: row, action: action, value: value, values: values,
                                          formRevision: formRevision, door: door,
                                          device: device, chat: chat, expecting: expecting, renderer: renderer)
        if let failure = outcome.failure { throw failure }
        if outcome.effects == .unknown {
            throw WireFailure(code: "page_effects_unknown", message: outcome.words ?? "This action's effects are unknown. Read its current state.",
                              cause: nil, effects: .unknown)
        }
        return outcome.words
    }

    public func actOutcome(page id: String, row: String, action: String, value: String? = nil, values: [String: PartFace.Value]? = nil,
                           formRevision: String? = nil, door: String, device: String? = nil,
                           chat: String? = nil, expecting: PartFace.Call? = nil, renderer: UUID? = nil,
                           operation: UUID? = nil, undoOf: UUID? = nil, inHand: InHand? = nil,
                           shown: ShownRequest? = nil) async throws -> FaceActOutcome {
        if let operation, let held = acts.admit(operation) {
            switch held {
            case .running(let since): return .underWay(since: since)
            case .ended(let outcome): return outcome
            }
        }
        do {
            let outcome = try await answer(page: id, row: row, action: action, value: value, values: values, formRevision: formRevision,
                                           door: door, device: device, chat: chat, expecting: expecting, renderer: renderer,
                                           operation: operation, undoOf: undoOf, inHand: inHand, shown: shown)
            if let operation { acts.end(operation, outcome) }
            return outcome
        } catch {
            if let operation {
                if let refused = error as? PartCallError {
                    acts.end(operation, .interrupted(WireFailure(code: refused.code, message: refused.message, cause: nil, effects: .none)))
                } else { acts.end(operation, .interrupted(error)) }
            }
            throw error
        }
    }

    public func acting(_ operation: UUID?) -> Bool {
        if case .running? = operation.flatMap({ acts[$0] }) { return true }
        return false
    }

    private func answer(page id: String, row: String, action: String, value: String?, values: [String: PartFace.Value]?,
                        formRevision: String?, door: String, device: String?, chat: String?, expecting: PartFace.Call?, renderer: UUID?,
                        operation: UUID?, undoOf: UUID?, inHand: InHand?, shown: ShownRequest?) async throws -> FaceActOutcome {
        guard door != "mac" || expecting != nil else {
            throw PartCallError(code: "drawn_call_missing", message: "This control names nothing to do; nothing changed.")
        }
        let refreshed = itemDemands[id] == nil ? await standing(page: id) : await refresh(page: id)
        try Task.checkCancellation()
        let transient = door == "mac" && !stopped ? reads[id]?.transient : nil
        let snapshot = transient ?? refreshed ?? currentSnapshot(id)
        guard let run else { throw PartCallError(code: "no_action", message: "Nothing runs a row's call here.") }
        let undoKey = UndoKey(page: id, row: row, door: door, device: device, renderer: renderer)
        if let undoOf {
            guard action == "undo", value == nil, values == nil, let inverse = inverses[undoKey], inverse.operation == undoOf,
                  inverse.call.matches(expecting), currentSnapshot(id)?.part == inverse.part, currentSnapshot(id)?.version == inverse.version else {
                throw PartCallError(code: "undo_unavailable", message: "This can no longer be undone here; nothing changed.")
            }
            inverses.removeValue(forKey: undoKey)
            let tap = Tap(page: id, row: row, action: "undo", door: door, device: device, chat: chat,
                          decided: inverse.tap.decided, renderer: renderer)
            return await perform(inverse.call, tap: tap, operation: operation, undoKey: undoKey, run: run)
        }
        if let error = snapshot?.error { throw error }
        if action == PartFace.Ask.action {
            guard value == nil, values == nil, formRevision == nil, let expecting,
                  let ask = snapshot?.drawnFace?.ask(at: row, calling: expecting) else {
                throw PartCallError(code: "stale_row", message: "This changed just before that, so nothing was sent. Try again if you still want to.")
            }
            if let held = ask.held { throw PartCallError(code: "ask_held", message: "Held while " + held + "; this tap was not sent.") }
            return try await run(expecting, Tap(page: id, row: row, action: action, door: door, device: device, chat: chat, decided: false,
                                                renderer: renderer, inHand: inHand, showing: transient?.version))
        }
        if action == PartFace.About.action {
            guard transient != nil, value == nil, values == nil, formRevision == nil, let expecting, expecting.action == action,
                  let face = snapshot?.drawnFace, expecting.args["about"].map({ face.holds(about: $0.stringValue ?? "") }) != false else {
                throw PartCallError(code: "stale_row", message: "This changed after you pointed at it.")
            }
            return try await run(expecting, Tap(page: id, row: row, action: action, door: door, device: device, chat: chat, decided: false,
                                                renderer: renderer))
        }
        let stem = ((snapshot?.levers ?? []) + (snapshot?.keyLevers ?? [])).flatMap(\.allRows).filter { $0.id == row }
        let face = snapshot?.drawnFace?.allRows.filter { $0.id == row } ?? []
        let native = decides(page: id)
        if let values {
            guard value == nil else { throw PartCallError(code: "invalid_form_values", message: "Submit fields or a control value, never both.") }
            let stemForms = ((snapshot?.levers ?? []) + (snapshot?.keyLevers ?? [])).compactMap(\.block)
            let faceForms = snapshot?.drawnFace?.sections.compactMap(\.block) ?? []
            let forms = stemForms.map { ($0, true) } + faceForms.map { ($0, native) }
            guard let (form, decided) = forms.first(where: { $0.0.key == row && $0.0.kind == "form" }) else {
                throw PartCallError(code: "stale_form", message: "This form is no longer here; nothing was sent.")
            }
            guard form.protected != true, form.fields?.contains(where: { $0.kind == "secret" }) != true else {
                throw PartCallError(code: "protected_entry_required", message: "Use this form's protected entry owner. No values were accepted.")
            }
            if let doors = form.doors, !doors.contains(door) {
                throw PartCallError(code: "other_door", message: "This form runs from \(doors.joined(separator: " or ")).")
            }
            let tap = Tap(page: id, row: row, action: action, door: door, device: device, chat: chat, decided: decided, renderer: renderer,
                          showing: transient?.version, formRevision: formRevision)
            try tap.checkFormRevision(form.revision)
            guard let submit = form.submit?.first(where: { $0.id == action }), let call = submit.call else {
                throw PartCallError(code: "stale_form", message: "This form no longer offers that; nothing was sent.")
            }
            guard submit.runs(from: door) else {
                throw PartCallError(code: "other_door", message: "This submit action is unavailable from this door.")
            }
            if let reason = submit.unavailable { throw PartCallError(code: "action_unavailable", message: reason) }
            guard let expecting, call.matches(expecting) else {
                throw PartCallError(code: "stale_form", message: "This form changed just before that, so nothing was sent. Check it, then send it again if you still want to.")
            }
            let issues = form.formIssues(values: values)
            guard issues.isEmpty else {
                return FaceActOutcome(failure: WireFailure(code: "invalid_form_values", message: "Check the marked form fields.",
                    cause: nil, effects: .none, fields: issues), effects: .none)
            }
            let submitted = PartFace.Call(call.action, values.merging(call.actionArguments) { _, fixed in fixed })
            return await perform(submitted, tap: tap, operation: operation, undoKey: undoKey, run: run)
        }
        guard formRevision == nil else {
            throw PartCallError(code: "invalid_form_values", message: "A form revision accompanies its object values.")
        }
        let origins: [(rows: [PartFace.Row], decided: Bool)] = [(stem, true), (face, native)]
        guard origins.contains(where: { !$0.rows.isEmpty }) else {
            throw PartCallError(code: "stale_row", message: "This is no longer here; nothing changed.")
        }
        let call: PartFace.Call
        let decided: Bool
        if action == "set" {
            guard let held = origins.lazy.compactMap({ origin in origin.rows.compactMap(\.control).first.map { ($0, origin.decided) } }).first else {
                throw PartCallError(code: "stale_row", message: "This can no longer be set here; nothing changed.")
            }
            guard let value, let made = held.0.settingCall(value) else {
                throw PartCallError(code: "no_control", message: "This takes no such value; nothing changed.")
            }
            (call, decided) = (made, held.1)
        } else {
            guard let held = origins.lazy.compactMap({ origin in
                origin.rows.flatMap { $0.actions ?? [] }.first(where: { $0.id == action }).map { ($0, origin.decided) }
            }).first else {
                throw PartCallError(code: "stale_row", message: "This is no longer offered here; nothing changed.")
            }
            let named = held.0
            if let reason = named.unavailable { throw PartCallError(code: "action_unavailable", message: reason) }
            if !named.runs(from: door), let doors = named.doorWords {
                throw PartCallError(code: "other_door", message: "\(named.label) runs from the \(doors); nothing changed.")
            }
            guard let made = named.call else {
                throw PartCallError(code: "opens", message: "\(named.label) opens a place; the door goes there and nothing runs.")
            }
            (call, decided) = (made, held.1)
        }
        if let expecting, !call.matches(expecting) {
            throw PartCallError(code: "stale_row", message: "This changed just before that, so nothing was done. Try again if you still want to.")
        }
        inverses = inverses.filter {
            $0.key.page != id || $0.key.door != door || $0.key.device != device || $0.key.renderer != renderer
        }
        if call.action == Self.readAgain, let part = call.args["part"]?.stringValue {
            let revision = await again(page: id, part: part)?.pageRevision
            return FaceActOutcome(effects: .none, accepted: true, revision: revision)
        }
        let tap = Tap(page: id, row: row, action: action, door: door, device: device, chat: chat, decided: decided, renderer: renderer,
                      inHand: inHand, shown: shown, showing: transient?.version)
        if transient != nil {
            var outcome = try await run(call, tap)
            outcome.revision = reads[id]?.transient?.pageRevision
            return outcome
        }
        return await perform(call, tap: tap, operation: operation, undoKey: undoKey, run: run)
    }

    public func shown(page id: String) -> PartFace? {
        ((stopped ? nil : reads[id]?.transient) ?? currentSnapshot(id))?.drawnFace
    }

    private func perform(_ call: PartFace.Call, tap: Tap, operation: UUID?, undoKey: UndoKey, run: Run) async -> FaceActOutcome {
        let id = tap.page, row = tap.row
        let owner = currentSnapshot(id)
        do {
            var outcome = try await run(call, tap)
            let read = await refresh(page: id, holding: row)
            outcome.revision = snapshots[id]?.pageRevision
            if let operation, let inverse = outcome.undo, outcome.effects != .unknown {
                if let read, let owner, currentSource(id)?.part == owner.part, read.part == owner.part, read.version == owner.version {
                    inverses = inverses.filter {
                        $0.key.page != id || $0.key.door != tap.door || $0.key.device != tap.device || $0.key.renderer != tap.renderer
                    }
                    inverses[undoKey] = Inverse(operation: operation, call: inverse, tap: tap, part: read.part, version: read.version)
                }
            }
            if outcome.accepted, outcome.effects != .unknown, tap.action == "set", read?.status == .ready {
                let sections = (read?.levers ?? []) + (read?.keyLevers ?? []) + (read?.drawnFace?.sections ?? [])
                let control = sections.flatMap(\.allRows).first(where: { $0.id == row && $0.control != nil })?.control
                if let number = control?.number, call.sets(row: row) {
                    outcome.committed = [FaceCommittedField(id: "value", value: .double(number.value))]
                } else if let control, let submitted = call.args["value"], case .string(let value) = submitted,
                          call.matches(control.settingCall(value)), let text = control.text {
                    outcome.committed = [FaceCommittedField(id: "value", value: .string(text))]
                }
            }
            return outcome
        } catch {
            _ = await refresh(page: id, holding: row)
            if let failure = error as? ToolFailureError {
                let effects: FaceEffects = switch failure.effects {
                case .none: .none
                case .occurred, .partial: .known
                case .unknown: .unknown
                }
                return .interrupted(WireFailure(code: failure.code ?? "page_action_failed", message: failure.message,
                    cause: failure.instruction, effects: effects,
                    fields: failure.argumentPath.map { [$0: failure.message] }))
            }
            return .interrupted(error)
        }
    }

    public func reconcile(page: String, row: String, value: String?, values: [String: PartFace.Value]? = nil,
                          expecting: PartFace.Call, operation: UUID?) async -> FaceActOutcome {
        switch operation.flatMap({ acts[$0] }) {
        case .running(let since)?: return .underWay(since: since)
        case .ended(var outcome)? where !outcome.unresolved:
            outcome.accepted = true
            return outcome
        default: break
        }
        let read = await refresh(page: page)
        guard let read, read.status == .ready else {
            return FaceActOutcome(words: read?.error?.message ?? "The page has not returned a current reading.", effects: .unknown)
        }
        let sections = (read.levers ?? []) + (read.keyLevers ?? []) + (read.drawnFace?.sections ?? [])
        let rows = sections.flatMap(\.allRows).filter { $0.id == row }
        if values == nil, let value, let control = rows.compactMap(\.control).first, expecting.matches(control.settingCall(value)),
           let saved = control.saved {
            if control.reads(value) {
                return FaceActOutcome(words: "It is saved as you set it.", effects: .known, accepted: true,
                                      committed: control.text.map { [FaceCommittedField(id: "value", value: .string($0))] })
            }
            return FaceActOutcome(failure: WireFailure(code: "value_not_in_place",
                message: control.text == nil ? "It is saved as \u{201C}" + control.words(saved) + "\u{201D} now."
                    : "What is saved now is not what you wrote.",
                cause: nil, effects: .none), effects: .none, accepted: true)
        }
        let forms = sections.filter { $0.block?.kind == "form" && $0.block?.key == row }
        let face = PartFace(sections: [.init(id: "current", rows: rows)] + forms)
        return FaceActOutcome(words: "The current page does not establish this action's effect.\n" + face.text(), effects: .unknown)
    }
}
