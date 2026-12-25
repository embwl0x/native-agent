import Accessibility
import SwiftUI
import Foundation
// Blueprint: | `FaceFormView.swift` | Shared public and protected field drawing (each field's control drawn by `FaceControlLook`, a protected form always in the system's look; a protected form whose host draws its actions draws its secret field as the sheet's hero, full width and 36 pt tall with a visible focus ring, puts focus in it, leaves Return to the host's default button, and draws nothing while it has no field and nothing to report), validation and retained form settlement (main's drawing where the form is not in the house look: a protected or secret form, the phone, and every section `FaceFence.keepsMain` keeps; in the house look, `look`, the outcome said once as a row's is (`FaceActOutcome.said`), its words only when they say something else, a reason a field error already gives drawn only at the field, and refusals, field errors and an unresolved act in the trouble ink), a form refused by its own validation or the owner scrolled to its first wrong field in the order drawn with the caret in it and the field and reason spoken, and whether a form holds edits not yet submitted |

public enum FaceSwitchTint {
    public static let on = Color.primary.opacity(0.5)
}

@MainActor enum FaceFieldInput {
    static func line(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text).modifier(FaceFieldLook()).accessibilityLabel(label).faceInput()
    }
    static func lines(_ label: String, text: Binding<String>) -> some View {
        let shape = RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous)
        return TextEditor(text: text).font(.body).frame(minHeight: 160)
            .scrollContentBackground(.hidden)
            .padding(6)
            .background(Color.primary.opacity(0.04), in: shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1).allowsHitTesting(false) }
            .accessibilityLabel(label)
            .faceInput()
    }
    static func toggle(_ label: String, value: Binding<Bool>) -> some View {
        FaceToggleInput(label: label, value: value)
    }
    static func choice(_ label: String, options: [PartFace.Control.Option], value: Binding<String>, allowsEmpty: Bool) -> some View {
        FaceChoiceInput(label: label, options: options, value: value, allowsEmpty: allowsEmpty)
    }
    static func date(_ label: String, value: Binding<Date>) -> some View {
        DatePicker(label, selection: value, displayedComponents: .date).labelsHidden()
    }
    static func number(_ label: String, words: String, increment: @escaping () -> Void, decrement: @escaping () -> Void) -> some View {
        Stepper { Text(words).monospacedDigit() } onIncrement: { increment() } onDecrement: { decrement() }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(label)
            .accessibilityValue(words)
    }
}

extension FacePageSession {
    private func formKey(_ block: PartFace.Block, field: String, section: String) -> String {
        draftKey(.init(section: section, row: block.key)) + "/field:" + String(field.utf8.count) + ":" + field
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

    public func setFormValue(_ value: PartFace.Value, field: String, block: PartFace.Block, section: String) {
        guard block.protected != true, let spec = block.fields?.first(where: { $0.id == field }), spec.kind != "secret" else { return }
        drafts.set(value, for: formKey(block, field: field, section: section), baseline: spec.value ?? .null)
        if let state = self[row: block.key], state.formErrors[field] != nil { state.formErrors[field] = nil }
        discardCheckResult(block.key)
    }

    public func clearForm(_ block: PartFace.Block, section: String) {
        for field in block.fields ?? [] { drafts.clear(formKey(block, field: field.id, section: section)) }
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
        let item = FaceItemID(section: section, row: block.key, block: true)
        guard !held(.init(section: section, row: block.key)), !held(item), action.unavailable == nil,
              block.protected != true, block.fields?.contains(where: { $0.kind == "secret" }) != true,
              action.runs(from: FaceView.door), block.doors?.contains(FaceView.door) != false else { return false }
        let values = formValues(block, section: section)
        let errors = validating ? block.formIssues(values: values) : [:]
        editRow(block.key).refuse(errors)
        guard errors.isEmpty else { return false }
        var edits: [String: String] = [:]
        for field in block.fields ?? [] { edits[field.id] = formKey(block, field: field.id, section: section) }
        submit(item, row: block.key, action: action.id, value: nil, call: action.call, door: door,
               values: values, formRevision: block.revision, formEdits: edits)
        return true
    }
}

struct FaceFormBlock: View {
    let block: PartFace.Block
    let section: String
    let session: FacePageSession
    let host: FaceHost
    private var door: any FaceDoor { host.door }
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecretForm) private var secretForm
    @Environment(\.faceProtectedEntry) private var protectedEntry
    @Environment(\.facePageKit) private var pageKit
    @Environment(\.facePageStage) private var pageStage
    @State private var confirming: (action: PartFace.Action, block: PartFace.Block?)?
    @FocusState private var focusedField: String?
    private var item: FaceItemID { .init(section: section, row: block.key, block: true) }
    private var protected: Bool { block.protected == true || block.fields?.contains(where: { $0.kind == "secret" }) == true }
    private var look: Bool { pageKit && !protected }
    private var unsupported: Bool {
        block.fields?.contains(where: { !["line", "lines", "choice", "switch", "number", "date", "secret"].contains($0.kind) }) == true
    }
    private var admitted: Bool { FaceView.door == "mac" && secretForm?.admits(block) == true }
    private var plain: PartFace.Block { protected ? block.withoutSecrets : block }
    private var confirmationBlock: PartFace.Block? { protected ? nil : block }
    private var hosted: Bool { admitted && secretForm?.hostsActions == true }
    private var hostedWithNothingToShow: Bool {
        guard hosted, (block.fields ?? []).isEmpty else { return false }
        let state = session[row: block.key]
        return state?.operation == nil && state?.refusal == nil && state?.formErrors.isEmpty != false
    }

    private func submit(_ action: PartFace.Action, from block: PartFace.Block) {
        if protected, admitted { secretForm?.submit(block, section: section, action: action, session: session) }
        else { session.submitForm(block, section: section, action: action, door: door) }
    }

    var body: some View {
        if FaceView.door != "mac", protected || block.doors == ["mac"] {
            note("This opens on your Mac.")
        } else if protected, !admitted {
            if let receiver = block.receiver, receiver.hasPrefix("keyring:"), let protectedEntry {
                if !pageStage.left { protectedEntry(block) }
            } else { note("This form requires its protected entry owner.") }
        } else if unsupported {
            note(PartFace.Block.updateNote)
        } else if let doors = block.doors, !doors.contains(FaceView.door) {
            note("This form opens on " + doors.map { $0 == "mac" ? "your Mac" : $0 == "phone" ? "your phone" : $0 }.joined(separator: " or ") + ".")
        } else if hostedWithNothingToShow {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(block.fields ?? []) { field in entry(field).id(place(field.id)) }
                if !hosted { FaceFlow(spacing: 12) {
                    ForEach((block.submit ?? []).filter { $0.runs(from: FaceView.door) }) { action in
                        Button(action.label) {
                            if action.role == .destructive { confirming = (action, confirmationBlock) }
                            else { submit(action, from: block) }
                        }
                        .buttonStyle(FaceActionButtonStyle(fill: nil))
                        .disabled(session.held(item) || action.unavailable != nil)
                        .help(action.unavailable ?? action.label)
                    }
                }
                ForEach((block.submit ?? []).filter { $0.runs(from: FaceView.door) && $0.unavailable != nil }) { action in
                    if let reason = action.unavailable { Text(action.label + ": " + reason).font(.caption).foregroundStyle(.secondary) }
                } }
                outcome
            }
            .padding(hosted ? EdgeInsets() : style.insets)
            .transformEnvironment(\.facePageKit) { if protected { $0 = false } }
            .task {
                guard hosted else { return }
                focusedField = block.fields?.first { $0.kind == "secret" }?.id
            }
            .onChange(of: secretForm?.entry.generation) { session.discardCheckResult(block.key) }
            .onChange(of: plain.fields) { session.discardCheckResult(block.key) }
            .onChange(of: session[row: block.key]?.refusals ?? 0) { old, now in
                guard now > old, pageStage.shown, let errors = session[row: block.key]?.formErrors,
                      let wrong = block.fields?.first(where: { errors[$0.id] != nil }), let reason = errors[wrong.id] else { return }
                host.reveal?(place(wrong.id))
                focusedField = wrong.id
                AccessibilityNotification.Announcement(wrong.label + ". " + reason).post()
            }
            .onChange(of: pageStage.left) { _, left in if left { confirming = nil } }
            .confirmationDialog(confirming?.action.label ?? "", isPresented: Binding(get: { confirming != nil && pageStage.shown }, set: { if !$0, !pageStage.folded { confirming = nil } }),
                                titleVisibility: .visible) {
                if let pending = confirming {
                    Button(pending.action.label, role: .destructive) {
                        submit(pending.action, from: pending.block ?? block); confirming = nil
                    }
                }
                Button("Cancel", role: .cancel) { confirming = nil }
            }
        }
    }

    @ViewBuilder private func entry(_ field: PartFace.FormField) -> some View {
        if field.kind == "secret", let secretForm, admitted, secretForm.hostsActions {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                Text(field.label).font(style.title)
                FaceHeroSecretField(id: field.id, label: field.label, placeholder: field.placeholder ?? field.label,
                    text: secretForm.entry.binding(field.id), focus: $focusedField)
                if let error = session[row: block.key]?.formErrors[field.id] { Text(error).font(.callout).foregroundStyle(style.inks.bad) }
            }
        } else if field.kind == "secret", let secretForm, admitted {
            VStack(alignment: .leading, spacing: 4) {
                Text(field.label).font(.callout)
                SecureField(field.placeholder ?? field.label, text: secretForm.entry.binding(field.id))
                    .textFieldStyle(.roundedBorder).privacySensitive().accessibilityLabel(field.label).faceInput()
                    .focused($focusedField, equals: field.id)
                if let error = session[row: block.key]?.formErrors[field.id] { Text(error).font(.caption).foregroundStyle(style.inks.bad) }
            }
        } else {
            FaceFormField(field: field, block: plain, section: section, session: session, focus: $focusedField, commit: commit)
        }
    }

    private func place(_ field: String) -> FaceItemID { .init(section: section, row: block.key + "/" + field, block: true) }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(style.insets)
    }

    private func commit() {
        let actions = (block.submit ?? []).filter { $0.runs(from: FaceView.door) && $0.unavailable == nil }
        guard let action = actions.first(where: { $0.role == .primary }) ?? (actions.count == 1 ? actions.first : nil) else { return }
        if action.role == .destructive { confirming = (action, confirmationBlock) }
        else { submit(action, from: block) }
    }

    @ViewBuilder private var outcome: some View {
        if let refusal = session[row: block.key]?.refusal {
            Text(refusal.localizedDescription).foregroundStyle(look ? style.inks.outcome(refusal.effects) : style.inks.bad).textSelection(.enabled)
        }
        let fields = Set((block.fields ?? []).map(\.id))
        ForEach((session[row: block.key]?.formErrors ?? [:]).keys.filter { !fields.contains($0) }.sorted(), id: \.self) { key in
            if let words = session[row: block.key]?.formErrors[key] { Text(key + ": " + words).foregroundStyle(look ? style.inks.trouble : style.inks.bad) }
        }
        if let operation = session.operation(for: block.key) {
            if let outcome = operation.outcome, !operation.checking, look {
                let line = outcome.said(besides: Array((session[row: block.key]?.formErrors ?? [:]).values))
                if let line {
                    Text(line).foregroundStyle(outcome.unresolved ? style.inks.trouble : style.inks.outcome(outcome.failure?.effects ?? .known))
                        .textSelection(.enabled)
                }
                if let words = outcome.words, outcome.adds(words, to: line) { Text(words).textSelection(.enabled) }
                if outcome.unresolved { Button("Check") { session.check(item, door: door) }.buttonStyle(FaceActionButtonStyle(fill: nil)) }
            } else if let outcome = operation.outcome, !operation.checking {
                if let failure = outcome.failure { Text(failure.localizedDescription).foregroundStyle(style.inks.bad).textSelection(.enabled) }
                if let words = outcome.words { Text(words).textSelection(.enabled) }
                if outcome.unresolved {
                    Text("Not sure that went through. Check before sending again.").foregroundStyle(.secondary)
                    Button("Check") { session.check(item, door: door) }.buttonStyle(FaceActionButtonStyle(fill: nil))
                }
            } else {
                FaceWaitingLine(words: operation.cancelling ? "Waiting on cancellation…" : "Waiting on " + door.waitingOn + "…",
                                cancel: { session.cancel(item) }, cancelLabel: door.cancellationLabel, cancelling: operation.cancelling)
            }
        }
    }
}

private struct FaceFormField: View {
    let field: PartFace.FormField
    let block: PartFace.Block
    let section: String
    let session: FacePageSession
    let focus: FocusState<String?>.Binding
    let commit: () -> Void
    @Environment(\.faceStyle) private var style
    @Environment(\.facePageKit) private var pageKit
    private var value: PartFace.Value { session.formValue(field, block: block, section: section) }
    private func set(_ value: PartFace.Value) { session.setFormValue(value, field: field.id, block: block, section: section) }
    private var text: Binding<String> {
        Binding(get: {
            switch value {
            case .string(let text): text
            case .int(let number): String(number)
            case .double(let number): String(number)
            default: ""
            }
        }, set: { set(.string($0)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(field.label).font(.callout)
            control
            if let error = session[row: block.key]?.formErrors[field.id] {
                Text(error).font(.caption).foregroundStyle(pageKit ? style.inks.trouble : style.inks.bad)
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var control: some View {
        switch field.kind {
        case "line":
            FaceFieldInput.line(field.label, placeholder: field.placeholder ?? field.label, text: text).onSubmit(commit)
                .focused(focus, equals: field.id)
        case "number":
            if let scale = field.sliderScale {
                FaceSlider(label: field.label, value: Double(text.wrappedValue).flatMap { $0.isFinite ? $0 : nil }, scale: scale) {
                    set(.double($0))
                }
                .focused(focus, equals: field.id)
            } else {
                HStack {
                    FaceFieldInput.line(field.label, placeholder: field.placeholder ?? field.label, text: text).onSubmit(commit)
                        .focused(focus, equals: field.id)
                    if let number = Double(text.wrappedValue), number.isFinite {
                        FaceFieldInput.number(field.label, words: text.wrappedValue, increment: { changeNumber(number, direction: 1) },
                                              decrement: { changeNumber(number, direction: -1) }).labelsHidden()
                    }
                }
            }
        case "date":
            HStack {
                FaceFieldInput.line(field.label, placeholder: field.placeholder ?? "ISO 8601 date", text: text).onSubmit(commit)
                    .focused(focus, equals: field.id)
                if let date = UserDisplayFormatters.parseISOTimestamp(text.wrappedValue) {
                    FaceFieldInput.date(field.label, value: Binding(get: { date }, set: { set(.string($0.ISO8601Format())) }))
                }
            }
        case "lines":
            FaceFieldInput.lines(field.label, text: text)
                .focused(focus, equals: field.id)
                #if os(macOS)
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    commit(); return .handled
                }
                #endif
        case "switch":
            FaceFieldInput.toggle(field.label, value: Binding(get: { value == .bool(true) }, set: { set(.bool($0)) }))
                .focused(focus, equals: field.id)
            if value == .null { Text("Not set").font(.caption).foregroundStyle(.secondary) }
        case "choice":
            FaceFieldInput.choice(field.label, options: field.options ?? [], value: text, allowsEmpty: true)
                .focused(focus, equals: field.id)
        default:
            Text("This field needs a door that supports " + field.kind + ".").foregroundStyle(.secondary)
        }
    }

    private func changeNumber(_ number: Double, direction: Double) {
        let changed = number + direction * (field.step ?? 1)
        guard changed.isFinite, field.min.map({ changed >= $0 }) != false, field.max.map({ changed <= $0 }) != false else { return }
        set(.double(changed))
    }
}

struct FaceChoiceMenu: View {
    let options: [PartFace.Control.Option]
    let depth: Int
    let value: Binding<String>

    private var leaves: [PartFace.Control.Option] { options.filter { ($0.path?.count ?? 1) <= depth + 1 } }
    private var nested: [PartFace.Control.Option] { options.filter { ($0.path?.count ?? 1) > depth + 1 } }
    private var groups: [String] {
        var seen = Set<String>()
        return nested.compactMap { $0.path?[depth] }.filter { seen.insert($0).inserted }
    }

    var body: some View {
        if !leaves.isEmpty {
            Picker("", selection: value) {
                ForEach(leaves) { Text($0.path?.last ?? $0.label).tag($0.id) }
            }.pickerStyle(.inline).labelsHidden()
        }
        ForEach(groups, id: \.self) { group in
            Menu(group) {
                FaceChoiceMenu(options: nested.filter { $0.path?[depth] == group }, depth: depth + 1, value: value)
            }
        }
    }
}

private struct FaceHeroSecretField: View {
    let id: String
    let label: String
    let placeholder: String
    let text: Binding<String>
    let focus: FocusState<String?>.Binding
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NativeAgentRadius.inline, style: .continuous)
        let focused = focus.wrappedValue == id
        SecureField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.body)
            .privacySensitive()
            .accessibilityLabel(label)
            .faceInput()
            .focused(focus, equals: id)
            .padding(.horizontal, NativeAgentSpacing.md)
            .frame(maxWidth: .infinity, minHeight: NativeAgentSpacing.xl + NativeAgentSpacing.md, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: shape)
            .overlay {
                shape.strokeBorder(Color.primary.opacity(focused ? 0.85 : contrast == .increased ? 0.4 : 0.18), lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .simultaneousGesture(TapGesture().onEnded { focus.wrappedValue = id })
    }
}
