import NativeAgentShared
import SwiftUI
// Blueprint: | `ConversationPaneView.swift` | One of the agent's panes: the shared FaceView over its page slot and door, its leaves drawn as a page's are, its line a caption directly under the bar's or tab's title and above its sections, which scroll above its levers held as a fixed strip at its foot that no filter hides (under a bar that carries its title and Close, the strip draws neither, its levers in the bar's own quiet words, and every part of the face starts on the pane's one inset, the first a row-gap under the bar, its drawn structure changing (a section, its block's kind, its rows or the columns) crossfading in place in a HUD pane unless Reduce Motion is on, while it tells its host its natural height for the presentation it draws: the face's full height, at least one row, with the strip and insets, once the body and the strip of that revision have each measured), each act through its door told to its host as the user's touch, its session the pane's one (`PaneSessions`, so drafts, selection, folds and scroll go with the pane between its hosts; made only while its slot holds the pane, and a private one when drawn offscreen or once the pane is gone), its scroll position held there as a page's is, the presentation it draws handed to that session while it is the host that took the pane last (so Send, Keep and asks set the pane's pending edits first) and, when it is on screen, named to `PaneLook` as mounted, a link on it followed as a page follows one (an approval opening its detail sheet) and one that fails said in place, and what keeps it from drawing (its reader refused, or its face not ready) told to its host, its end told to its host with the page it was kept as, if it was, its last face held while its host lets it go; a HUD pane window and the Work pane's Pane tab host it |

struct ConversationPaneView: View {
    struct Drawn: Equatable {
        let face: PartFace
        let levers: [PartFace.Section]
    }

    let page: String
    var barred = false
    var touched: (@MainActor () -> Void)?
    var ended: (@MainActor (String?) -> Void)?
    var undrawn: (@MainActor (String) -> Void)?
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var host = UUID()
    @State private var offscreen = FacePageSession()
    @State private var last: Drawn?
    @State private var held: Measure?
    @State private var foot: Measure?
    @State private var issue: String?
    @State private var followed: String?
    @State private var activityTarget: ActivityTarget?

    private struct ActivityTarget: Identifiable {
        let reference: WorkOverviewReference
        var id: String { reference.kind.rawValue + ":" + reference.id }
    }

    var body: some View {
        let parts = PageFaceKey.paneParts(page)
        let snapshot = parts == nil ? nil : appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self)
        let drawn = snapshot.flatMap(Self.drawn)
        let shown = drawn ?? (snapshot == nil ? last : nil)
        let revision = snapshot?.version
        let session = quietOffscreenRead ? offscreen : appModel.paneSessions.session(page, live: snapshot != nil) ?? offscreen
        let presenting = drawn.map { FacePageSession.Presented(version: revision, revision: snapshot?.pageRevision, face: $0.face) }
        let unable = issue ?? snapshot.flatMap { drawn == nil ? $0.error?.message ?? "its face is \($0.status.rawValue)" : nil }
        let inset = Self.inset(under: shown?.face.line, barred: barred)
        let levers = shown.map { Self.strip($0.levers, barred: barred) } ?? []
        let natural: Measure? = barred && shown != nil ? held.flatMap { content in
            guard content.revision == revision, levers.isEmpty || foot?.revision == revision else { return nil }
            return Measure(height: inset.top + inset.bottom + max(content.height, FaceStyle.hudPane.minimumHeight)
                + (levers.isEmpty ? 0 : NativeAgentSpacing.sm + (foot?.height ?? 0)), revision: revision)
        } : nil
        VStack(spacing: NativeAgentSpacing.sm) {
            ScrollView {
                Group {
                    if let face = shown?.face {
                        FaceView(face: face, door: door, session: session, leaf: { FacePageView.leaf($0) })
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    } else {
                        Text("When I open a pane in this conversation, it shows up here.")
                            .font(ShellType.label)
                            .foregroundStyle(NativeAgentShell.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .animation(barred ? Animation.respecting(NativeAgentMotion.crossfade, reduceMotion: reduceMotion || quietOffscreenRead) : nil,
                           value: Self.structure(shown?.face))
                .background { Self.probe(revision) { held = $0 } }
                .padding(.horizontal, inset.leading)
            }
            .scrollPosition(id: Binding(get: { session.scrollAnchor }, set: { session.scrollAnchor = $0 }), anchor: .top)
            .scrollIndicators(barred ? .never : .automatic)
            .scrollEdgeEffectStyle(quietOffscreenRead ? nil : .soft, for: .bottom)
            if !levers.isEmpty {
                FaceView(face: PartFace(sections: levers), door: door, session: session, leaf: { FacePageView.leaf($0) }, filters: false)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(Strip(barred: barred, side: inset.leading))
                    .background { Self.probe(revision) { foot = $0 } }
            }
        }
        .padding(.top, inset.top)
        .padding(.bottom, inset.bottom)
        .transformEnvironment(\.faceStyle) { if barred { $0 = .hudPane } }
        .preference(key: Natural.self, value: natural)
        .modifier(FaceObservation(demand: parts == nil ? nil : .key(.page(page)), reported: $issue))
        .safeAreaInset(edge: .bottom) {
            if let issue { FaceObservationIssue(text: issue) }
            if let followed { FaceObservationIssue(text: followed) }
        }
        .sheet(item: $activityTarget) { target in
            MacWorkOverviewDetail(reference: target.reference) { activityTarget = nil }
        }
        .onChange(of: unable) { _, now in
            if let now { undrawn?(now) }
        }
        .accessibilityIdentifier("conversation.pane")
        .onChange(of: drawn, initial: true) { _, now in
            if let now { last = now }
        }
        .onAppear {
            if quietOffscreenRead {
                offscreen.presented = presenting
            } else {
                appModel.paneSessions.present(page, by: host, presenting, claiming: true)
            }
        }
        .onChange(of: presenting) { _, now in
            if quietOffscreenRead { offscreen.presented = now } else { appModel.paneSessions.present(page, by: host, now) }
        }
        .onChange(of: quietOffscreenRead || drawn == nil ? nil : revision, initial: true) { old, now in
            PaneLook.unmount(page, old)
            PaneLook.mount(page, now)
        }
        .onDisappear {
            if quietOffscreenRead {
                offscreen.presented = nil
            } else if appModel.paneSessions.leave(page, by: host) {
                PaneLook.unmount(page, revision)
            }
        }
        .onChange(of: snapshot?.version) { previous, now in
            guard previous != nil, now == nil, let ended else { return }
            let catalog = appModel.face.slot(PageFaceKey.catalog).value(as: PartFaceCatalog.self)
            let kept = parts.flatMap { parts -> String? in
                guard case .success? = catalog?.claims[parts.id] else { return nil }
                return parts.id
            }
            ended(kept)
        }
    }

    private var door: ClosureFaceDoor {
        appModel.pageDoor(page: page, open: open, canAct: { [touched] in
            touched?()
            return true
        })
    }

    private static func drawn(_ snapshot: PartFaceSnapshot) -> Drawn? {
        snapshot.drawnFace.map { face in
            Drawn(face: PartFace(line: face.line, sections: face.sections, detail: face.detail, columns: face.columns),
                  levers: snapshot.drawnLevers)
        }
    }

    static func strip(_ levers: [PartFace.Section], barred: Bool) -> [PartFace.Section] {
        guard barred else { return levers }
        return levers.map { section in
            var strip = section
            strip.rows = section.rows.map { row in
                guard let actions = row.actions, actions.contains(where: { $0.id == "pane.close" }) else { return row }
                var bare = PartFace.Row(id: row.id, title: "", detail: row.detail, value: row.value, at: row.at, symbol: row.symbol,
                                        tone: row.tone, open: row.open, actions: actions.filter { $0.id != "pane.close" }, control: row.control,
                                        rows: row.rows, inline: row.inline, expands: row.expands, read: row.read, running: row.running,
                                        meter: row.meter, pageRevision: row.pageRevision)
                bare.ask = row.ask
                return bare
            }
            return strip
        }
    }

    static func inset(under line: String?, barred: Bool) -> EdgeInsets {
        let side = FacePageView.standaloneInset
        return EdgeInsets(top: barred || line?.isEmpty == false ? 0 : side, leading: side, bottom: barred ? NativeAgentSpacing.xs : side,
                          trailing: side)
    }

    struct Strip: ViewModifier {
        let barred: Bool
        let side: CGFloat

        func body(content: Content) -> some View {
            content
                .padding(.horizontal, barred ? side - ShellPlainButtonStyle.wordPad : side)
                .transformEnvironment(\.faceStyle) { if barred { $0 = .hudLevers } }
        }
    }

    struct Measure: Equatable {
        let height: CGFloat
        let revision: String?
    }

    struct Natural: PreferenceKey {
        static let defaultValue: Measure? = nil

        static func reduce(value: inout Measure?, nextValue: () -> Measure?) {
            value = nextValue() ?? value
        }
    }

    static func probe(_ revision: String?, measured: @escaping @MainActor (Measure) -> Void) -> some View {
        Color.clear
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { measured(Measure(height: $0, revision: revision)) }
            .id(revision)
    }

    static func structure(_ face: PartFace?) -> [String] {
        guard let face else { return [] }
        return ["\(face.columns ?? 0)"] + face.sections.map { section in
            ([section.id, section.block?.kind ?? "", section.style.map { "\($0)" } ?? ""] + section.allRows.map(\.id)).joined(separator: "|")
        }
    }

    private func open(_ link: String) {
        followed = nil
        Task {
            do { _ = try await MacFaceLinks.follow(link, appModel: appModel) { activityTarget = ActivityTarget(reference: $0) } }
            catch { followed = error.localizedDescription }
        }
    }
}
