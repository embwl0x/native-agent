import NativeAgentShared
import SwiftUI
// Blueprint: | `WaitingPopover.swift` | What the user doesn't know yet where it was pressed, the same card in the window, the HUD and from the menu bar: Today's line, what waits on them with its answers, what they asked for that is done and what is new, taken from Today's own drawing; a waiting row opens its matter here whole with its answers and a way back, while an answer's link goes where it leads; what stood in full view while it was open is told as seen when it closes, and nothing new is Today's one line; drawn on the Inbox's own session so an answer on its way or refused reads the same in both |

extension View {
    func waitingPopover(_ press: WaitingPress, edge: Edge = .bottom) -> some View {
        popover(isPresented: Binding(get: { press.shown }, set: { press.shown = $0 }), arrowEdge: edge) { WaitingPopover(press: press) }
    }
}

private struct WaitingPopover: View {
    let press: WaitingPress
    @Environment(AppModel.self) private var appModel
    @State private var height: CGFloat = 0
    @State private var seen: [String: PartFace.Row] = [:]
    private enum Place { case back, summary }
    @AccessibilityFocusState private var reading: Place?
    @FocusState private var back: Bool
    private static let width: CGFloat = 380, tallest: CGFloat = 460, shortest: CGFloat = 64

    private var page: PartFaceSnapshot? { appModel.face.slot(.page("inbox")).value(as: PartFaceSnapshot.self) }

    private var today: PartFaceSnapshot? { appModel.face.slot(.page("today")).value(as: PartFaceSnapshot.self) }

    private struct Sight: Equatable {
        let ended: Bool
        let content: CGFloat
        let frame: CGFloat
    }

    var body: some View {
        let list = appModel.waitingList
        let matter = press.opened.flatMap { id in list.matters.first { $0.id == id } }
        let face: PartFace? = matter.map { whole($0) } ?? (press.note == nil ? card(list) : nil)
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            let alone = matter != nil || press.note != nil
            if alone {
                Button("All that's new", systemImage: "chevron.left") { press.show(nil) }
                    .buttonStyle(.shellPlain)
                    .font(ShellType.labelMedium)
                    .keyboardShortcut("[", modifiers: .command)
                    .focused($back)
                    .accessibilityFocused($reading, equals: .back)
            }
            if let refusal = press.refusal {
                Text(refusal).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
            }
            if !alone {
                Text(line).font(ShellType.labelMedium).foregroundStyle(ShellInk.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($reading, equals: .summary)
            }
            if matter == nil, let note = press.note {
                FacePageView(page: "inbox", rowID: note).id(note).frame(height: Self.tallest)
            } else if let face, !face.sections.isEmpty {
                ScrollView {
                    FaceView(face: face, door: door(matter, list), session: appModel.pageSessions.page("inbox"),
                             leaf: { FacePageView.leaf($0) }, reading: page?.pageRevision)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
                }
                .readingPieces(enabled: matter == nil) { appModel.sawNews($0) }
                .onScrollGeometryChange(for: Sight.self, of: { geometry in
                    Sight(ended: geometry.contentSize.height > 0 && geometry.visibleRect.maxY >= geometry.contentSize.height - 1,
                          content: geometry.contentSize.height, frame: geometry.containerSize.height)
                }) { _, now in
                    guard now.ended, matter == nil else { return }
                    for row in news.flatMap(\.rows) where row.id.hasPrefix("news:") && !row.id.hasPrefix(KnownWord.piecePrefix) || row.id.hasPrefix("ending:") {
                        seen[row.id] = row
                    }
                }
                .frame(height: min(max(height, Self.shortest), Self.tallest))
            }
        }
        .macFaceStyle()
        .environment(\.faceRowNotes, appModel.rowNotes)
        .padding(NativeAgentSpacing.lg)
        .frame(width: Self.width, alignment: .leading)
        .animation(NativeAgentMotion.standard, value: press.opened)
        .animation(NativeAgentMotion.standard, value: press.note)
        .modifier(FaceObservation(demand: .key(.page("inbox"))))
        .modifier(FaceObservation(demand: .key(.page("today"))))
        .onChange(of: press.opened ?? press.note, initial: true) { old, now in
            back = now != nil
            if now != nil { reading = .back }
            else if old != nil { reading = .summary }
        }
        .onChange(of: list) { _, now in
            if let opened = press.opened, !now.matters.contains(where: { $0.id == opened }) { press.show(nil) }
        }
        .onDisappear { appModel.sawNews(Array(seen.values)) }
    }

    private var news: [PartFace.Section] { today?.drawnFace?.news ?? [] }

    private var line: String {
        guard let today else { return "Reading what's new for you…" }
        return today.drawnFace?.line ?? today.error?.message ?? "I can't see what's new right now."
    }

    private func card(_ list: WaitingFace) -> PartFace {
        let waiting = list.matters.isEmpty && list.issue == nil ? [] : [PartFace.Section(id: "waiting", title: "Waiting on you", style: .list,
            footer: list.issue.map { "I couldn't read everything that waits on you.\n" + $0 },
            rows: list.matters.map { $0.row(open: Self.link($0)) })]
        return PartFace(sections: waiting + news)
    }

    private func whole(_ matter: WaitingMatter) -> PartFace {
        var row = page?.drawnFace?.allRows.first { $0.id == matter.rowID } ?? matter.row(whole: true)
        if matter.session == nil, matter.kind == .approval || matter.kind == .inbox { row.open = nil }
        return PartFace(sections: [.init(id: "waiting", style: .list, rows: [row])])
    }

    private func door(_ matter: WaitingMatter?, _ list: WaitingFace) -> ClosureFaceDoor {
        appModel.pageDoor(page: "inbox", open: { link in
            if matter == nil, let picked = list.matters.first(where: { Self.link($0) == link }) { press.open(picked, appModel) }
            else { press.follow(link, from: matter ?? list.matters.first { $0.actions.contains { $0.open == link } }, appModel) }
        })
    }

    private static func link(_ matter: WaitingMatter) -> String { "page:inbox/" + matter.id }
}

extension AppModel {
    func sawNews(_ rows: [PartFace.Row]) {
        guard !rows.isEmpty else { return }
        Task {
            do { try await client.act(.sawNews(rows: rows)).checkedAcknowledgement() }
            catch { setFailureStatus(error, action: "keep what you have seen") }
        }
    }
}
