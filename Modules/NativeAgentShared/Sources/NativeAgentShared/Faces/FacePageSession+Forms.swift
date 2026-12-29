import Foundation
// Blueprint: | `FacePageSession+Forms.swift` | Public form drafts and the revision and pane showing the first edit belongs to |

extension FacePageSession {
    private func formID(_ block: PartFace.Block, section: String) -> FaceItemID {
        FaceItemID(section: section, row: block.key, block: true)
    }

    private func formKey(_ block: PartFace.Block, field: String, section: String) -> String {
        draftKey(formID(block, section: section)) + "/field:" + String(field.utf8.count) + ":" + field
    }

    public func formValues(_ block: PartFace.Block, section: String) -> [String: PartFace.Value] {
        guard block.protected != true, block.fields?.contains(where: { $0.kind == "secret" }) != true else { return [:] }
        var values: [String: PartFace.Value] = [:]
        for field in block.fields ?? [] {
            var value = formValue(field, block: block, section: section)
            if ["number", "date", "choice"].contains(field.kind), case .string(let text) = value,
               text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            if field.kind == "number", case .string(let text) = value, let number = Double(text), number.isFinite { value = .double(number) }
            if value != .null { values[field.id] = value }
        }
        return values
    }

    func formValue(_ field: PartFace.FormField, block: PartFace.Block, section: String) -> PartFace.Value {
        drafts.value(formKey(block, field: field.id, section: section), seed: field.value ?? .null)
    }

    public func formBaseline(_ block: PartFace.Block, section: String) -> [String: PartFace.Value] {
        var values: [String: PartFace.Value] = [:]
        for field in block.fields ?? [] {
            values[field.id] = drafts.baseline(formKey(block, field: field.id, section: section), seed: field.value ?? .null)
        }
        return values
    }

    private func origin(_ block: PartFace.Block, section: String) -> FaceEditDrafts.Origin {
        let keys = drafts.subjects(in: formID(block, section: section))
        return keys.first.flatMap { drafts.origin($0) } ?? currentOrigin(block, section: section)
    }

    private func currentOrigin(_ block: PartFace.Block, section: String) -> FaceEditDrafts.Origin {
        .init(revision: block.revision, showing: block.submit?.compactMap { $0.call?.paneShowing }.first,
              form: formID(block, section: section))
    }

    func formChanged(_ block: PartFace.Block, section: String) -> Bool {
        origin(block, section: section) != currentOrigin(block, section: section)
    }

    func formReplaced(_ block: PartFace.Block, section: String) -> Bool {
        origin(block, section: section).showing != currentOrigin(block, section: section).showing
    }

    public func setFormValue(_ value: PartFace.Value, field: String, block: PartFace.Block, section: String) {
        guard block.protected != true, let spec = block.fields?.first(where: { $0.id == field }), spec.kind != "secret" else { return }
        drafts.set(value, for: formKey(block, field: field, section: section), baseline: spec.value ?? .null,
                   origin: origin(block, section: section))
        if let state = self[row: block.key], state.formErrors[field] != nil { state.formErrors[field] = nil }
        discardCheckResult(block.key)
    }

    public func clearForm(_ block: PartFace.Block, section: String) {
        for key in drafts.subjects(in: formID(block, section: section)) { drafts.clear(key) }
        self[row: block.key]?.formErrors = [:]
        discardCheckResult(block.key)
    }

    func formEdited(_ block: PartFace.Block, section: String) -> Bool {
        (block.fields ?? []).contains { field in
            let key = formKey(block, field: field.id, section: section)
            return drafts.revision(key) != nil && drafts.value(key, seed: field.value ?? .null) != (field.value ?? .null)
        }
    }

    @discardableResult
    func submitForm(_ block: PartFace.Block, section: String, action: PartFace.Action, door: any FaceDoor, validating: Bool = true) -> Bool {
        let item = formID(block, section: section)
        guard !held(.init(section: section, row: block.key)), !held(item), action.unavailable == nil,
              block.protected != true, block.fields?.contains(where: { $0.kind == "secret" }) != true,
              action.runs(from: FaceView.door), block.doors?.contains(FaceView.door) != false else { return false }
        let source = origin(block, section: section)
        guard !formReplaced(block, section: section) else { return false }
        let values = formValues(block, section: section)
        let errors = validating ? block.formIssues(values: values) : [:]
        editRow(block.key).refuse(errors)
        guard errors.isEmpty else { return false }
        var edits: [String: String] = [:]
        for field in block.fields ?? [] { edits[field.id] = formKey(block, field: field.id, section: section) }
        submit(item, row: block.key, action: action.id, value: nil, call: action.call, door: door,
               values: values, formRevision: source.revision, formEdits: edits)
        return true
    }
}
