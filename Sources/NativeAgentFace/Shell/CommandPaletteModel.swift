import Foundation
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `CommandPaletteModel.swift` | An open palette's one set of candidates, their words made ready off main as they arrive and narrowed in the same keystroke, in the HUD after the pane acts the words name, its selection, the passages the body finds for exactly those words, and a Return held for them until their first result |

@MainActor
@Observable
final class CommandPaletteSelection {
    var id: String?
    private(set) var reveal: String?
    private(set) var reveals = 0

    func start(at first: String?) {
        if id != nil { id = nil }
        show(first)
    }

    func move(to row: String) {
        id = row
        show(row)
    }

    private func show(_ row: String?) {
        reveal = row
        reveals &+= 1
    }
}

@MainActor
@Observable
final class CommandPaletteModel: Identifiable {
    struct Match: Equatable, Identifiable {
        let row: PartFace.Row
        let target: FacePaletteTarget?
        var id: String { row.id }
    }

    struct Reading: Equatable {
        var rows: [Match] = []
        var count = 0
        var state: FaceReadState = .waiting(on: "search")
        var failures: [String: WireFailure] = [:]
        var searching = false

        var isWaiting: Bool { if case .waiting = state { true } else { false } }

        func marked(_ selected: String?) -> Match? {
            selected == nil ? rows.first : rows.first { $0.id == selected }
        }
    }

    nonisolated let id = UUID()
    let selection = CommandPaletteSelection()
    var deskOnly: Bool { didSet { if deskOnly != oldValue { changed() } } }
    var query = "" { didSet { if query != oldValue { changed() } } }

    init(deskOnly: Bool) {
        self.deskOnly = deskOnly
    }

    private func changed() {
        issue = nil
        done = nil
        returned = false
        arrival = nil
        if deskOnly || passages?.query != PaletteRanking.words(query) { passages = nil }
        narrow()
        selection.start(at: shown.rows.first?.id)
    }

    private(set) var shown = Reading()
    private(set) var arrival: Match?
    var issue: String?
    var done: String?
    var observationIssue: String?
    var passageIssue: String? { didSet { if passageIssue != oldValue { narrow() } } }
    @ObservationIgnored private var returned = false
    @ObservationIgnored private let reads = LatestRead()
    @ObservationIgnored private var ranking = PaletteRanking()
    @ObservationIgnored private var failures: [String: WireFailure] = [:]
    @ObservationIgnored private var state: FaceReadState?
    @ObservationIgnored private var passages: PalettePassagesFace?

    var passageQuery: String? {
        let words = PaletteRanking.words(query)
        return !deskOnly && shown.state == .ready && !words.isEmpty ? words : nil
    }

    func returnPressed() -> Match? {
        let mark = shown.marked(selection.id)
        returned = mark == nil && (shown.isWaiting || shown.searching)
        return mark
    }

    func read(_ face: PaletteFace?) {
        guard let face else { return }
        Task {
            await reads.read({ await PaletteRanking.prepared(face.candidates) }, publish: { prepared in
                ranking = prepared
                failures = face.sourceFailures
                state = face.state
                narrow()
            })
        }
    }

    func read(_ face: PalettePassagesFace?) {
        guard let face else { return }
        passages = face
        narrow()
    }

    private func narrow() {
        let next = found()
        if shown != next { shown = next }
        guard returned else { return }
        if let mark = shown.marked(selection.id) { arrival = mark }
        else if shown.isWaiting || shown.searching { return }
        returned = false
    }

    private func found() -> Reading {
        let words = PaletteRanking.words(query)
        let searches = !deskOnly && !words.isEmpty
        let matches = ranking.matches(query, deskOnly: deskOnly, passages: passages)
        var failures = deskOnly ? self.failures.filter { $0.key == "desk" } : self.failures
        if searches, passages?.query == words { failures.merge(passages?.sourceFailures ?? [:]) { first, _ in first } }
        if searches, let passageIssue { failures["passages"] = WireFailure(code: "palette_passages", message: passageIssue, cause: nil, effects: .none) }
        let acts = deskOnly ? [] : HUDController.shared.commands(for: query)
        var rows = acts.prefix(PaletteRanking.shownAtOnce).map { Match(row: $0, target: nil) }
        rows += matches.shown.prefix(PaletteRanking.shownAtOnce - rows.count).map { Match(row: $0.row, target: $0.target) }
        let counting = passages?.query != words || passages?.additionalMessages == nil
        var status = state ?? .waiting(on: "search")
        if deskOnly, case .waiting? = state { status = .ready }
        return Reading(rows: rows, count: acts.count + matches.count, state: status, failures: failures,
                       searching: status == .ready && searches && counting && passageIssue == nil)
    }
}

struct CommandPaletteField: View {
    @Bindable var model: CommandPaletteModel
    private var prompt: String { model.deskOnly ? "Find an active Desk item…" : "Find anything…" }
    let submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Image(systemName: "magnifyingglass").foregroundStyle(ShellInk.quiet).accessibilityHidden(true)
            TextField("", text: $model.query, prompt: Text(prompt).foregroundStyle(ShellInk.quiet))
                .textFieldStyle(.plain).font(ShellType.body).focused($focused)
                .onSubmit(submit)
            if model.deskOnly {
                Button("Search everywhere") { model.deskOnly = false; focused = true }
                    .font(ShellType.labelMedium).buttonStyle(.shellPlain)
            }
            if !model.query.isEmpty {
                Button("Clear") { model.query = ""; focused = true }
                    .font(ShellType.labelMedium).buttonStyle(.shellPlain).accessibilityLabel("Clear search")
            }
        }
        .padding(NativeAgentSpacing.md)
        .onAppear { focused = true }
    }
}

struct CommandPaletteReader: View {
    @Environment(AppModel.self) private var appModel
    @Bindable var model: CommandPaletteModel

    var body: some View {
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .modifier(FaceObservation(demand: .palette(view: model.id),
                                      reported: $model.observationIssue))
            .modifier(FaceObservation(demand: model.passageQuery.map { .palettePassages(view: model.id, query: $0) },
                                      reported: $model.passageIssue))
            .onChange(of: appModel.face.slot(.palette(model.id)).value(as: PaletteFace.self), initial: true) { _, face in model.read(face) }
            .onChange(of: appModel.face.slot(.palettePassages(model.id)).value(as: PalettePassagesFace.self)) { _, face in model.read(face) }
    }
}
