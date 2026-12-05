import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFaces+Acts.swift` | Drawn-call admission, protected entry, inverse receipts and effect reconciliation |

extension PartFaces {
    /// Secret bytes go directly to the validated Keychain owner, outside an ordinary page call.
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
              submit.call == expecting, expecting.action == receiver, expecting.args.isEmpty else {
            throw PartCallError(code: "stale_secret_form", message: "This protected form changed. Keep the entry and read its current page.")
        }
        let name = String(receiver.dropFirst("keyring:".count))
        guard Keyring.validName(name), let fields = form.fields, fields.count == 1,
              let field = fields.first, field.kind == "secret", field.value == nil else {
            throw PartCallError(code: "invalid_secret_form", message: "A keyring form names one secret field and a valid keyring name.")
        }
        return (name, field.id)
    }

    /// The user taps a row's action (or changes its control, `action` "set" with the new `value`) at one of the user's doors. The call
    /// is read from the page as it stands now, never from the door: a row or action that is gone refuses, and so does an action that runs
    /// only from other doors. A caller holding the selected call can require it to match before anything runs. The call then runs through
    /// the user's door; the page reads again after it.
    public func act(page id: String, row: String, action: String, value: String? = nil, values: [String: PartFace.Value]? = nil,
                    formRevision: String? = nil, door: String, device: String? = nil,
                    chat: String? = nil, expecting: PartFace.Call? = nil, renderer: UUID? = nil,
                    expectedPageRevision: String? = nil) async throws -> String? {
        let outcome = try await actOutcome(page: id, row: row, action: action, value: value, values: values,
                                          formRevision: formRevision, door: door,
                                          device: device, chat: chat, expecting: expecting, renderer: renderer,
                                          expectedPageRevision: expectedPageRevision)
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
                           operation: UUID? = nil, undoOf: UUID? = nil, expectedPageRevision: String? = nil) async throws -> FaceActOutcome {
        let refreshed: PartFaceSnapshot?
        if itemDemands[id] != nil, door == "mac" || expectedPageRevision != nil || undoOf == nil { refreshed = await refresh(page: id) }
        else { refreshed = nil }
        let transient = door == "mac" && !stopped ? reads[id]?.transient : nil
        let snapshot: PartFaceSnapshot?
        if door == "mac" || (door == "phone" && expectedPageRevision != nil) {
            try Task.checkCancellation()
            guard let expectedPageRevision, refreshed?.error == nil,
                  (transient?.pageRevision ?? publishedRevision(id)) == expectedPageRevision else {
                throw PartCallError(code: "stale_row", message: "This page changed after it was shown. Read the page again before acting.")
            }
            guard expecting != nil else {
                throw PartCallError(code: "drawn_call_missing", message: "Read the page again before acting.")
            }
            snapshot = transient ?? currentSnapshot(id)
        } else {
            snapshot = refreshed ?? snapshots[id]
        }
        guard let run else { throw PartCallError(code: "no_action", message: "Nothing runs a row's call here.") }
        let undoKey = UndoKey(page: id, row: row, door: door, device: device, renderer: renderer)
        if let undoOf {
            guard action == "undo", value == nil, values == nil, let inverse = inverses[undoKey], inverse.operation == undoOf,
                  expecting == inverse.call, currentSnapshot(id)?.part == inverse.part, currentSnapshot(id)?.version == inverse.version else {
                throw PartCallError(code: "undo_unavailable", message: "This owner no longer offers that inverse. Read the page again.")
            }
            inverses.removeValue(forKey: undoKey)
            let tap = Tap(page: id, row: row, action: "undo", door: door, device: device, chat: chat,
                          decided: inverse.tap.decided, renderer: renderer)
            return await perform(inverse.call, tap: tap, operation: operation, undoKey: undoKey, run: run)
        }
        if let error = snapshot?.error { throw error }
        // Where each matching row came from decides who decides its call: the stem's own rows (the page's levers, the key levers, every row
        // of a page the stem registered) are the user's; a row of any other page (the agent's own) is the agent's, so the tap only asks.
        // The stem's rows are read first, so a key lever's action that rides a face row runs as the lever it is; a face never takes a
        // lever's row id or a key lever's action id (`PartFace.bound` refuses both when it draws).
        let stem = ((snapshot?.levers ?? []) + (snapshot?.keyLevers ?? [])).flatMap(\.allRows).filter { $0.id == row }
        let face = snapshot?.drawnFace?.allRows.filter { $0.id == row } ?? []
        let parent = rootPage(id)
        let native = stemPages.contains(parent) || items[parent] != nil
        if let values {
            guard value == nil else { throw PartCallError(code: "invalid_form_values", message: "Submit fields or a control value, never both.") }
            let stemForms = ((snapshot?.levers ?? []) + (snapshot?.keyLevers ?? [])).compactMap(\.block)
            let faceForms = snapshot?.drawnFace?.sections.compactMap(\.block) ?? []
            let forms = stemForms.map { ($0, true) } + faceForms.map { ($0, native) }
            guard let (form, decided) = forms.first(where: { $0.0.key == row && $0.0.kind == "form" }) else {
                throw PartCallError(code: "stale_form", message: "That form is no longer on the \(id) page. Read the page again.")
            }
            guard form.protected != true, form.fields?.contains(where: { $0.kind == "secret" }) != true else {
                throw PartCallError(code: "protected_entry_required", message: "Use this form's protected entry owner. No values were accepted.")
            }
            if let doors = form.doors, !doors.contains(door) {
                throw PartCallError(code: "other_door", message: "This form runs from \(doors.joined(separator: " or ")).")
            }
            guard form.revision == formRevision else {
                throw PartCallError(code: "form_conflict", message: "This form changed while it was being edited. Keep your draft and read its current values.")
            }
            guard let submit = form.submit?.first(where: { $0.id == action }), let call = submit.call else {
                throw PartCallError(code: "stale_form", message: "This form no longer offers that submit action. Read the page again.")
            }
            guard submit.runs(from: door) else {
                throw PartCallError(code: "other_door", message: "This submit action is unavailable from this door.")
            }
            if let reason = submit.unavailable { throw PartCallError(code: "action_unavailable", message: reason) }
            guard let expecting, expecting == call else {
                throw PartCallError(code: "stale_form", message: "This form's submit call changed after it was shown. Read the page again.")
            }
            let issues = form.formIssues(values: values)
            guard issues.isEmpty else {
                return FaceActOutcome(failure: WireFailure(code: "invalid_form_values", message: "Check the marked form fields.",
                    cause: nil, effects: .none, fields: issues), effects: .none)
            }
            let submitted = PartFace.Call(call.action, values.merging(call.args) { _, fixed in fixed })
            let tap = Tap(page: id, row: row, action: action, door: door, device: device, chat: chat, decided: decided, renderer: renderer)
            return await perform(submitted, tap: tap, operation: operation, undoKey: undoKey, run: run)
        }
        guard formRevision == nil else {
            throw PartCallError(code: "invalid_form_values", message: "A form revision accompanies its object values.")
        }
        let origins: [(rows: [PartFace.Row], decided: Bool)] = [(stem, true), (face, native)]
        guard origins.contains(where: { !$0.rows.isEmpty }) else {
            throw PartCallError(code: "stale_row", message: "That row is no longer on the \(id) page; nothing changed.")
        }
        let call: PartFace.Call
        let decided: Bool
        if action == "set" {
            guard let held = origins.lazy.compactMap({ origin in origin.rows.compactMap(\.control).first.map { ($0, origin.decided) } }).first else {
                throw PartCallError(code: "stale_row", message: "That row of the \(id) page holds no control now; nothing changed.")
            }
            guard let value, let made = held.0.settingCall(value) else {
                throw PartCallError(code: "no_control", message: "That row of the \(id) page takes no such value; nothing changed.")
            }
            (call, decided) = (made, held.1)
        } else {
            guard let held = origins.lazy.compactMap({ origin in
                origin.rows.flatMap { $0.actions ?? [] }.first(where: { $0.id == action }).map { ($0, origin.decided) }
            }).first else {
                throw PartCallError(code: "stale_row", message: "That row of the \(id) page no longer offers that; nothing changed.")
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
        if let expecting, expecting != call {
            throw PartCallError(code: "stale_row", message: "That row's call changed after it was shown. Read the page again before acting.")
        }
        inverses = inverses.filter {
            $0.key.page != id || $0.key.door != door || $0.key.device != device || $0.key.renderer != renderer
        }
        let tap = Tap(page: id, row: row, action: action, door: door, device: device, chat: chat, decided: decided, renderer: renderer)
        if transient != nil { return try await run(call, tap) }
        return await perform(call, tap: tap, operation: operation, undoKey: undoKey, run: run)
    }

    private func perform(_ call: PartFace.Call, tap: Tap, operation: UUID?, undoKey: UndoKey, run: Run) async -> FaceActOutcome {
        let id = tap.page, row = tap.row
        let owner = currentSnapshot(id)
        do {
            var outcome = try await run(call, tap)
            let read = await refresh(page: id)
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
                if let control = sections.flatMap(\.allRows).first(where: { $0.id == row && $0.control != nil })?.control,
                   let submitted = call.args["value"], case .string(let value) = submitted,
                   control.settingCall(value) == call, let text = control.text {
                    outcome.committed = [FaceCommittedField(id: "value", value: .string(text))]
                }
            }
            return outcome
        } catch {
            await refresh(page: id)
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

    /// A read settles a field only when its current owner proves the exact submitted value under the same call.
    public func reconcile(page: String, row: String, value: String?, values: [String: PartFace.Value]? = nil,
                          expecting: PartFace.Call) async -> FaceActOutcome {
        let read = await refresh(page: page)
        guard let read, read.status == .ready else {
            return FaceActOutcome(words: read?.error?.message ?? "The page has not returned a current reading.", effects: .unknown)
        }
        let sections = (read.levers ?? []) + (read.keyLevers ?? []) + (read.drawnFace?.sections ?? [])
        let rows = sections.flatMap(\.allRows).filter { $0.id == row }
        if values == nil, let value, let control = rows.compactMap(\.control).first, control.settingCall(value) == expecting,
           control.text == value {
            return FaceActOutcome(words: "The field's current value matches this edit.", effects: .known, accepted: true,
                                  committed: [FaceCommittedField(id: "value", value: .string(value))])
        }
        let forms = sections.filter { $0.block?.kind == "form" && $0.block?.key == row }
        let face = PartFace(sections: [.init(id: "current", rows: rows)] + forms)
        return FaceActOutcome(words: "The current page does not establish this action's effect.\n" + face.text(), effects: .unknown)
    }
}
