import NativeAgentShared
import SwiftUI
// Blueprint: | `DocumentMergeView.swift` | A document changed on both sides: each passage both changed with what each side did to its words, whose and when, and the user's choice of one, the other or their own words, kept as a draft and asked about again when the saved side has moved since; what only one side changed stands, both whole versions and the one that would be saved a press away, and nothing saved until every choice is made |

struct DocumentMergeView: View {
    let document: PersonaDocSpec
    let merge: DocumentMerge
    let yours: String
    let drafts: FaceEditDrafts
    let save: @MainActor (String) async throws -> Void
    let back: @MainActor () -> Void
    @State private var whole: Whole?
    @State private var saving = false
    @State private var failure: String?

    private enum Whole: String { case yours, saved, together }
    private var choices: DocumentMerge.Choices { drafts.value(DocumentMerge.Choices.key(document.id), seed: .init()) }

    var body: some View {
        let made = choices
        let open = merge.changes.filter { !made.settled($0) }.count
        let together = open == 0 ? merge.text(made.pick) : nil
        VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
            Text("This changed while you were editing it.").font(ShellType.labelSemibold).foregroundStyle(ShellInk.text)
            Text(merge.changes.isEmpty
                 ? "Your changes and the saved ones are in different passages, so both stand. Nothing is saved until you save it."
                 : "Choose what each passage you both changed should say. Every other change stands. Nothing is saved until you save it.")
                .font(ShellType.label).foregroundStyle(ShellInk.quiet)
            ForEach(Array(merge.changes.enumerated()), id: \.element.id) { at, change in
                passage(change, made: made, title: "Passage \(at + 1) of \(merge.changes.count)")
            }
            HStack(spacing: NativeAgentSpacing.sm) {
                Button(saving ? "Saving…" : open == 0 ? "Save this version" : open == 1 ? "1 passage left to choose" : "\(open) passages left to choose") {
                    if let together { keep(together) }
                }
                .buttonStyle(.nativeAgentMain)
                .disabled(together == nil || saving)
                Button("Back to my draft", action: back)
                Spacer(minLength: 0)
                Button(whole == .yours ? "Hide my whole draft" : "My whole draft") { show(.yours) }
                Button(whole == .saved ? "Hide the whole saved version" : "The whole saved version") { show(.saved) }
                if together != nil { Button(whole == .together ? "Hide both together" : "Both together") { show(.together) } }
            }
            .font(ShellType.label)
            .buttonStyle(.shellPlain)
            if let failure { Text(failure).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled) }
            if let whole, let text = whole == .yours ? yours : whole == .saved ? document.content : together {
                FaceDocumentContent(text: text)
                    .id(whole)
                    .transition(NativeAgentMotion.reveal())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func passage(_ change: DocumentMerge.Change, made: DocumentMerge.Choices, title: String) -> some View {
        let pick = made.pick(change), settled = made.settled(change)
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            Text(title).font(ShellType.captionSemibold).foregroundStyle(ShellInk.quiet).accessibilityAddTraits(.isHeader)
            if pick != nil, !settled {
                Text("The saved version changed again after you chose. Look at this one once more.")
                    .font(ShellType.label).foregroundStyle(ShellInk.text).transition(NativeAgentMotion.reveal())
            }
            side(change.yours, from: change.before, whose: "Yours, in this draft", press: "Keep this", taken: settled && pick == .yours) { choose(.yours, for: change) }
            Divider()
            side(change.saved, from: change.before, whose: whose(change), press: "Take this", taken: settled && pick == .saved) { choose(.saved, for: change) }
            Divider()
            if case .own(let words)? = pick {
                HStack {
                    Text("In your own words").font(ShellType.caption).foregroundStyle(ShellInk.quiet)
                    Spacer(minLength: 0)
                    if settled { taken } else {
                        Button("Keep these words") { choose(.own(words), for: change) }.font(ShellType.label).buttonStyle(.shellPlain)
                    }
                }
                TextEditor(text: Binding(get: { words }, set: { write($0, for: change) }))
                    .textEditorStyle(.plain).scrollContentBackground(.hidden).font(ShellType.label).frame(minHeight: 88).faceInput()
                    .accessibilityLabel("Your own words for this passage")
            } else {
                Button("Write it myself") { choose(.own(change.yours.isEmpty ? change.saved : change.yours), for: change) }
                    .font(ShellType.label).buttonStyle(.shellPlain)
            }
        }
        .padding(NativeAgentSpacing.md)
        .shellCard()
        .animation(NativeAgentMotion.spring, value: settled)
    }

    private var taken: some View {
        Text("Chosen").font(ShellType.captionSemibold).foregroundStyle(ShellInk.text).transition(NativeAgentMotion.pop())
    }

    private func side(_ words: String, from before: String, whose: String, press: String, taken chosen: Bool,
                      take: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            HStack {
                Text(whose).font(ShellType.caption).foregroundStyle(ShellInk.quiet)
                Spacer(minLength: 0)
                if chosen { taken } else { Button(press, action: take).font(ShellType.label).buttonStyle(.shellPlain) }
            }
            DocumentMergeWords(words: words, before: before)
        }
    }

    private func whose(_ change: DocumentMerge.Change) -> String {
        let known = document.passages ?? []
        let now = TextPassages.name(change.saved), was = TextPassages.name(change.before)
        let latest = known.first { $0.name == now && $0.gone != true } ?? known.first { $0.name == was && $0.gone == true }
        let who = switch latest?.by {
        case "agent": "Mine"
        case "user": "Yours, saved from somewhere else"
        case "lesson": "Mine, from a lesson"
        case "memory": "From my memory"
        default: "As it is saved now"
        }
        let when = (latest?.at ?? document.updatedAt).flatMap(UserDisplayFormatters.parseISOTimestamp)
        return [who, when?.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }.joined(separator: ", ")
    }

    private func choose(_ pick: DocumentMerge.Pick, for change: DocumentMerge.Change) {
        var next = choices
        next.choose(pick, for: change)
        drafts.set(next, for: DocumentMerge.Choices.key(document.id), baseline: .init())
    }

    private func write(_ words: String, for change: DocumentMerge.Change) {
        var next = choices
        next.write(words, for: change)
        drafts.set(next, for: DocumentMerge.Choices.key(document.id), baseline: .init())
    }

    private func show(_ next: Whole) {
        withAnimation(NativeAgentMotion.spring) { whole = whole == next ? nil : next }
    }

    private func keep(_ text: String) {
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do { try await save(text) } catch { failure = error.localizedDescription }
        }
    }
}
