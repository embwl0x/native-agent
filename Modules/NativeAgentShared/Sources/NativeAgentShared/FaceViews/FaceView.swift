import SwiftUI
import Accessibility
import Foundation
#if os(macOS)
import AppKit
#endif
// Blueprint: | `FaceView.swift` | Shared page renderer, adaptive sections, the face's columns and folded runs on the door's one section gap (across and down alike as seen), the session's one attention (`FaceAttention`: what is pointed at) handed to all it draws, with the ground whose click lets go, what it draws of what it is given the newest `FaceArrivals` let in, moved by the change it names, its sections as `FaceDrawing` drew them (levers first, a folded lever at the page's end) and one pass over what changed (`follow`: reads, keyboard order, the place held); given a `FacePageFrame` it is a page: its title, find field and the sections that say they are its tools (`tools`), wherever they stand, stay above its one scroll, the page is put back where the user was (`FaceRecord`: its place, and the keyboard on the row, control, button or Find that had it) and Escape in Find puts folds and place back; what its rows need of it handed down in one object kept for its life (`FaceHost`); columns measured once per width, a card in them starting at the width its column has so it is laid out once, and keyboard row navigation over the rows drawn (a tool strip's hidden rows skipped; where its scroll reveals a row by its item (`FaceScroll`), a move or a moved selection to a row not built yet asks it to reveal the row and holds the focus in the session until the row is built); the page's own title and line on the door's page type, a line with no title above it in the door's detail type; in a list it is the list's own rows, its title, filter and sections handed to the list with nothing around them (no scroll reader, no stack), so the list lays out and scrolls each row |

@MainActor final class FaceHost {
    var door: any FaceDoor
    var move: (FaceItemID, Int) -> Void = { _, _ in }
    var leaf: ((PartFace.Block) -> AnyView)?
    var scroll: FaceScroll?
    var reveal: FaceScroll?
    let marks = FaceMarks()
    let arrivals = FaceArrivals()
    let press = FacePress()
    let filter = FaceFilterStand()

    init(door: any FaceDoor) { self.door = door }

    func door(_ scope: String?) -> any FaceDoor { scope.map { door.scoped(to: $0) } ?? door }
}

public struct FaceView: View {
    private let given: GivenFace
    private var shown: GivenFace { host.arrivals.drawn ?? given }
    private var face: PartFace { shown.face }
    private let adapter: any FaceDoor
    private let leaf: ((PartFace.Block) -> AnyView)?
    private let rowFilter: ((PartFace.Row) -> Bool)?
    private let inline: Bool
    private let filters: Bool
    private let strip: Bool
    private let page: FacePageFrame?
    @State private var localSession: FacePageSession
    private let retainedSession: FacePageSession?
    private var session: FacePageSession { retainedSession ?? localSession }
    @State private var viewer = UUID()
    @State private var host: FaceHost
    @FocusState private var focus: FaceFocus?
    @State private var stripHidden: Set<FaceItemID> = []
    @State private var spot = ScrollPosition()
    @State private var beat = 0
    @State private var carried: CGFloat = 0
    @Environment(\.faceListWidth) private var listWidth
    @Environment(\.faceScroll) private var scroll
    private var inList: Bool { listWidth != nil }
    @Environment(\.faceHoldsDocuments) private var holdsDocuments
    @Environment(\.faceFollowsMore) private var follows
    @Environment(\.faceLights) private var lights
    @Environment(\.findMarks) private var marks
    @Environment(\.faceStyle) private var style
    @Environment(\.facePageStage) private var pageStage
    @Environment(\.chatStage) private var chatStage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(face: PartFace, levers: [PartFace.Section] = [], words: String? = nil, keyed: [PartFace.Section] = [],
                door: any FaceDoor, session: FacePageSession, retaining: Bool = true, inline: Bool = false,
                leaf: ((PartFace.Block) -> AnyView)? = nil, rowFilter: ((PartFace.Row) -> Bool)? = nil, filters: Bool = true, strip: Bool = false,
                frame: FacePageFrame? = nil, reading: String? = nil) {
        given = GivenFace(face: face, levers: levers, words: words, keyed: keyed, reading: reading)
        adapter = door
        self.leaf = leaf
        self.rowFilter = rowFilter
        self.inline = inline
        self.filters = filters && !strip
        self.strip = strip
        page = frame
        retainedSession = retaining ? session : nil
        _localSession = State(initialValue: session)
        _host = State(initialValue: FaceHost(door: door))
    }

    public init(snapshot: PartFaceSnapshot, title: String, header: Bool = true, door: any FaceDoor, session: FacePageSession,
                retaining: Bool = true, leaf: ((PartFace.Block) -> AnyView)? = nil) {
        self.init(snapshot: snapshot, drawn: snapshot.drawnFace, title: title, header: header, door: door, session: session,
                  retaining: retaining, leaf: leaf)
    }

    public init(snapshot: PartFaceSnapshot?, drawn: PartFace?, title: String, header: Bool, door: any FaceDoor, session: FacePageSession,
                retaining: Bool = true, leaf: ((PartFace.Block) -> AnyView)? = nil, rowFilter: ((PartFace.Row) -> Bool)? = nil, filters: Bool = true,
                frame: FacePageFrame? = nil) {
        let face = drawn ?? PartFace(sections: [])
        self.init(face: header ? face : face.bare(line: nil),
                  levers: snapshot?.levers ?? [],
                  words: drawn == nil ? snapshot.map { $0.error?.message ?? title + " is " + $0.status.rawValue + "." } : nil,
                  keyed: drawn == nil ? snapshot?.keyLevers ?? [] : [], door: door, session: session, retaining: retaining, leaf: leaf,
                  rowFilter: rowFilter, filters: filters, frame: frame, reading: snapshot?.pageRevision)
    }

    #if os(iOS)
    public nonisolated static let door = "phone"
    #else
    public nonisolated static let door = "mac"
    #endif

    nonisolated static func drawnID(_ section: PartFace.Section, scope: String) -> String { drawnID(section.id, scope: scope) }
    nonisolated static func drawnID(_ section: String, scope: String) -> String { scope + ":" + section }

    private static func owned(_ item: FaceItemID) -> FaceItemID {
        FaceItemID(section: item.section.split(separator: ":", maxSplits: 1).last.map(String.init) ?? item.section, row: item.row)
    }

    private struct Outline: Equatable {
        let levers: [FaceDrawn]
        let keyed: [FaceDrawn]
        let face: [FaceDrawn]
        let sources: [PartFace.Section]
        var leading: [FaceDrawn] { levers.filter { $0.section.folded != true } }
        var trailing: [FaceDrawn] { levers.filter { $0.section.folded == true } }
        var all: [FaceDrawn] { leading + keyed + face + trailing }
        var tools: [FaceDrawn] { all.filter { $0.section.tools == true } }
        var order: [FaceItemID] { all.flatMap(\.order) }
        var stands: [FaceItemID] { all.flatMap(\.stands) }
    }

    private var outline: Outline {
        let shown = self.shown
        return Outline(levers: drawn(shown.levers, scope: "levers"), keyed: drawn(shown.keyed, scope: "keyed"),
                       face: drawn(shown.face.showing.sections, scope: "face"),
                       sources: (shown.levers + shown.keyed + shown.face.sections).filter { $0.more != nil })
    }

    private func drawn(_ sections: [PartFace.Section], scope: String) -> [FaceDrawn] {
        let folds = session.record.folds
        let query = filters ? session.filter : ""
        let cuts = session.cutsRows && scroll == nil && page == nil
        let detail = face.detail.map { "face:" + $0.of }
        let found = marks?.currentSource?.item
        return session.drawing.drawn(sections, scope: scope, shelf: scope + (filters ? "" : ".strip"), staying: session.staying,
                                     among: &host.arrivals.laid, live: { session.collections.section($0) },
                                     picks: { Self.drawnID($0, scope: scope) == detail ? rowFilter : nil }) { source in
            let id = Self.drawnID(source, scope: scope)
            return FaceDrawing.Reading(folds: folds, query: detail == nil || detail == id ? query : "",
                                       keeping: cuts ? [session.selection, session.scrollAnchor, found].compactMap { $0 }.filter { $0.section == id } : nil,
                                       found: found?.section == id ? found?.row : nil)
        }
    }

    private func itemDoor(_ request: FaceReadRequest) -> any FaceDoor {
        for source in outline.sources where session.collections.section(source).containsRow(where: { $0.id == request.key }) {
            if let scope = session.collections.scope(section: source, row: request.key) { return adapter.scoped(to: scope) }
        }
        return adapter
    }

    private var sectionFilter: String? { face.sections.compactMap(\.filter).first }
    private var searchableOwnsFilter: Bool {
        #if os(macOS)
        false
        #else
        inList && sectionFilter != nil
        #endif
    }
    private var showsFilter: Bool { filters && !searchableOwnsFilter && (session.showsFilter || sectionFilter != nil) }

    private var press: FacePress { listWidth?.press ?? host.press }

    private func look() {
        host.arrivals.redraw = { beat += 1 }
        host.arrivals.look(given, for: session, in: inList, press: press)
    }

    public var body: some View {
        let _ = beat
        let _ = look()
        #if os(macOS)
        if inList { pageContent(nil) }
        else {
            ScrollViewReader { reader in pageContent(FaceScroll { reader.scrollTo($0, anchor: $1) }) }
        }
        #else
        if filters, searchableOwnsFilter, let prompt = sectionFilter {
            pageContent(nil).searchable(text: Binding(get: { session.filter }, set: { session.filter = $0 }), prompt: Text(prompt))
        }
        else { pageContent(nil) }
        #endif
    }

    private func pageContent(_ own: FaceScroll?) -> some View {
        let outline = self.outline
        let names = session.documents.names(in: face)
        let motion = host.arrivals.motion(to: outline.all, marks: host.marks, still: filters && !session.filter.isEmpty,
                                          unseen: { !pageStage.shown || !chatStage.shown }, reduceMotion: reduceMotion)
        let reveal = page == nil ? scroll : own
        host.door = adapter
        host.move = move
        host.leaf = leaf
        host.scroll = reveal
        host.reveal = reveal ?? own
        return Group {
            if inList {
                contents(outline)
            } else if let page {
                paged(outline, in: page).modifier(FaceDialogs()).animation(motion, value: outline).modifier(FaceUnderPress(press: host.press))
            } else {
                VStack(alignment: .leading, spacing: style.stackGap) { contents(outline) }
                    .modifier(FaceWidth(held: session))
                    .modifier(FaceDialogs())
                    .animation(motion, value: outline)
                    .modifier(FaceUnderPress(press: host.press))
            }
        }
        .environment(session.attention)
        .background { if !strip { FaceAttentionGround(attention: session.attention) } }
        .onChange(of: face, initial: true) { _, now in name(now, names) }
        .onChange(of: names) { _, now in name(face, now) }
        .onPreferenceChange(FaceStripHidden.self) { stripHidden = $0 }
        .onChange(of: outline) { old, now in follow(old, now) }
        .onChange(of: shown.reading, initial: true) { _, now in if let now { session.read(now) } }
        .onChange(of: inList ? given : nil) { host.arrivals.arrive(press: press) }
        .onAppear {
            if inList { host.arrivals.arrive(press: press) }
            session.attach(viewer)
            hold(outline)
            if page != nil {
                host.marks.record = session.record
                host.marks.reveal = reveal
                host.marks.to = { spot.scrollTo(y: $0) }
                host.marks.carry = { by, curve in withAnimation(curve) { carried += by } }
                host.marks.settled = { session.awaitedFocus = nil }
                host.marks.stand([], outline.stands)
                host.marks.seek(session.record.place)
                if !Self.typing { restore(kept(in: outline)) }
            }
        }
        .onChange(of: holdsDocuments) { _, _ in hold(self.outline) }
        .onDisappear {
            if inline { session.inlineFocused = false }
            session.documents.release(viewer)
            session.collections.release(viewer)
            session.detach(viewer)
        }
        .onChange(of: focus) { old, next in
            if next != nil { session.awaitedFocus = nil }
            if inline { session.inlineFocused = next != nil }
            session.focus(moved: old?.item, to: next?.item)
            let back = host.marks.seeking && next == session.record.focus
            if let next { session.record.focus = next }
            guard let item = next?.item else { return }
            session.selection = item
            if back { return }
            host.marks.here()
            host.reveal?(item)
        }
        .onChange(of: session.recalls) {
            guard page != nil, let target = kept(in: outline) else { return }
            Task { show(target) }
        }
        .onChange(of: lights) {
            guard page != nil else { return }
            host.marks.rest()
            spot.scrollTo(edge: .top)
        }
        .onChange(of: session.sought, initial: true) { land(outline) }
        .onChange(of: session.filter) { old, now in if filters { find(was: old, now: now) } }
        #if os(macOS)
        .environment(\.faceInlineTextSelection, inline)
        .onKeyPress(.escape) {
            guard filters, session.showsFilter || !session.filter.isEmpty else { return .ignored }
            session.showsFilter = false
            session.filter = ""
            session.record.focus = session.selection.map(FaceFocus.row)
            return .handled
        }
        .background {
            if !inline && filters {
                Button("") { session.showsFilter = true; focus = .filter }
                    .keyboardShortcut("f", modifiers: .command).hidden().accessibilityHidden(true).faceInput()
            }
        }
        #endif
    }

    private func name(_ face: PartFace, _ documents: Set<String>?) {
        if let hand = adapter.hand { session.attention.speaks = hand }
        guard !strip, let documents else { return }
        session.attention.drawn(documents.union(face.abouts.keys))
    }

    private func paged(_ outline: Outline, in frame: FacePageFrame) -> some View {
        let tools = outline.tools
        let pinned = Set(tools.map(\.id))
        let rest = Outline(levers: outline.levers.filter { !pinned.contains($0.id) }, keyed: outline.keyed.filter { !pinned.contains($0.id) },
                           face: outline.face.filter { !pinned.contains($0.id) }, sources: outline.sources)
        return VStack(alignment: .leading, spacing: 0) {
            let stands = showsFilter || !tools.isEmpty || face.title?.isEmpty == false || face.line?.isEmpty == false
            let floats = showsFilter && !frame.pins, held = floats && (focus == .filter || !session.filter.isEmpty)
            let strip = VStack(alignment: .leading, spacing: style.stackGap) {
                heading
                if frame.pins { filterField } else if floats { FaceFilterGap(stand: host.filter, held: held) }
                ForEach(tools) { sectionView($0) }
            }
            if stands, frame.pins { frame.strip(AnyView(strip.modifier(FaceWidth(held: session)))) }
            frame.scroll(AnyView(ScrollView {
                frame.content(AnyView(VStack(alignment: .leading, spacing: style.stackGap) {
                    frame.head
                    if stands, !frame.pins { strip }
                    frame.lead
                    contents(rest, pinned: true)
                }.modifier(FaceWidth(held: session)))).coordinateSpace(.named(FacePlace.space))
                    .modifier(FaceCarried(whole: carried, done: carried).ignoredByLayout())
            }
            .environment(\.faceScroll, host.scroll)
            .scrollPosition($spot)
            .onScrollGeometryChange(for: FaceReach.self) { FaceReach($0) } action: { _, reach in host.marks.scrolled(reach) }
            .onScrollPhaseChange { _, phase in host.marks.moved(phase) }))
            .modifier(FaceFilterRoom(stand: host.filter, held: held))
            .overlay(alignment: .topLeading) {
                if floats { FaceFilterPlace(stand: host.filter, held: held, field: filterField) }
            }
            .coordinateSpace(.named(FaceFilterStand.space))
        }
        .defaultFocus($focus, kept(in: outline), priority: .userInitiated)
    }

    private func kept(in outline: Outline) -> FaceFocus? {
        let kept = session.record.focus ?? session.selection.map(FaceFocus.row)
        guard let item = kept?.item else { return showsFilter ? kept : session.selection.map(FaceFocus.row) }
        return outline.order.contains(item) ? kept : nil
    }

    private func follow(_ old: Outline, _ now: Outline) {
        if old.sources != now.sources || demands(old) != demands(now)
            || old.all.compactMap(\.document) != now.all.compactMap(\.document) { hold(now) }
        let moves = host.arrivals.moves
        session.carry(moves)
        if page != nil {
            host.marks.stand(old.stands, now.stands)
            Task { host.marks.passes() }
        }
        if let item = focus?.item, let home = moves[item] { show(.row(home.to)) }
        land(now)
        let was = old.order, order = now.order
        if was != order { reconcile(was, order, in: now) }
        if case .control(let item)? = focus, order.contains(item), !now.all.contains(where: { $0.controls.contains(item) }) { focus = .row(item) }
    }

    private func land(_ outline: Outline) {
        guard page != nil, let sought = session.sought else { return }
        for drawn in outline.all {
            guard let (above, row) = drawn.section.line(to: sought, in: Self.owned(.init(section: drawn.id, row: "")).section) else { continue }
            if drawn.section.folded == true { session[open: .section(drawn.id)] = true }
            for parent in above { session[open: .row(.init(section: drawn.id, row: parent))] = true }
            let item = FaceItemID(section: drawn.id, row: row)
            guard let line = drawn.lines.first(where: { $0.id == item }) else { return }
            if line.row.expands == true { session[open: .row(item)] = true }
            session.light(item)
            host.marks.rest()
            let quietly = session.seeksQuietly
            Task {
                host.scroll?(item, anchor: .center)
                if !quietly { show(.row(item)) }
            }
            return
        }
    }

    private func demands(_ outline: Outline) -> [FaceReadRequest] {
        outline.all.flatMap { drawn in
            drawn.demanded.map { FaceReadRequest(id: viewer, key: $0.id, expectedCall: $0.read, revision: drawn.section.revision) }
        }
    }

    private func hold(_ outline: Outline) {
        session.collections.hold(holdsDocuments ? outline.sources : [], items: holdsDocuments ? demands(outline) : [],
                                 by: viewer, door: adapter, anchor: session.scrollAnchor.map(Self.owned), itemDoor: itemDoor)
        session.documents.hold(holdsDocuments ? outline.all.compactMap(\.document) : [], by: viewer, door: adapter)
        if holdsDocuments, follows != nil {
            for source in outline.sources { session.collections.follow(source, door: adapter) }
        }
    }

    private func find(was old: String, now: String) {
        let record = session.record
        if old.isEmpty { record.before = record.place }
        if now.isEmpty {
            if page != nil {
                host.marks.seek(record.before)
                if record.focus != .filter { restore(kept(in: outline)) }
            }
            record.before = nil
        } else if let match = outline.all.lazy.compactMap(\.matches.first).first {
            host.marks.rest()
            host.scroll?(match)
        }
    }

    @ViewBuilder private var filterField: some View {
        if showsFilter {
            FaceFieldInput.line("Filter", placeholder: sectionFilter ?? "Filter", text: Binding(get: { session.filter }, set: { session.filter = $0 }))
                .focused($focus, equals: .filter)
                .onSubmit { if let match = outline.all.lazy.compactMap(\.matches.first).first { show(.row(match)) } }
                .modifier(FaceListEdge())
        }
    }

    @ViewBuilder private var heading: some View {
        if face.title?.isEmpty == false || face.line?.isEmpty == false {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                if let title = face.title, !title.isEmpty {
                    FaceWords(words: title, named: face.named, field: "title").font(style.pageTitle).accessibilityAddTraits(.isHeader)
                }
                if let line = face.line, !line.isEmpty {
                    FaceWords(words: line, named: face.named, field: "line").font(face.title?.isEmpty == false ? style.pageLine : style.detail).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(FaceListEdge())
        }
    }

    @ViewBuilder private func contents(_ outline: Outline, pinned: Bool = false) -> some View {
        if !pinned {
            heading
            filterField
        }
        sectionViews(outline.leading)
        if let words = shown.words, !words.isEmpty { Text(words).foregroundStyle(.secondary).textSelection(.enabled).modifier(FaceListEdge()) }
        sectionViews(outline.keyed)
        if let columns = face.columns, columns > 1 {
            sectionViews(outline.face, columns: columns)
            sectionViews(outline.trailing)
        } else {
            sectionViews(outline.face + outline.trailing)
        }
    }

    @ViewBuilder private func sectionViews(_ sections: [FaceDrawn], columns: Int = 1) -> some View {
        if inList {
            ForEach(sections) { sectionView($0) }
        } else if columns > 1 {
            FaceColumns(spacing: style.columnGap, lineSpacing: style.stackGap, columns: columns) {
                ForEach(sections) { drawn in
                    let span = drawn.section.span ?? 1
                    sectionView(drawn).environment(\.faceFillsRow, true)
                        .modifier(FaceWidth(starting: FaceColumns.width(of: span, in: session.width, spacing: style.columnGap, columns: columns)))
                        .layoutValue(key: FaceSpan.self, value: span)
                }
            }
        } else {
            ForEach(FaceColumnRun.runs(sections, foldsTogether: style.foldGap != nil)) { run in
                if run.folds {
                    VStack(alignment: .leading, spacing: style.gap == nil ? style.foldGap ?? 0 : style.stackGap) { ForEach(run.sections) { sectionView($0) } }
                } else if run.sections.count > 1 {
                    FaceColumns(spacing: style.columnGap, lineSpacing: style.stackGap) {
                        let width = FaceColumns.width(in: session.width, spacing: style.columnGap, count: run.sections.count)
                        ForEach(run.sections) { sectionView($0).modifier(FaceWidth(starting: width)) }
                    }
                } else {
                    ForEach(run.sections) { sectionView($0) }
                }
            }
        }
    }

    private func sectionView(_ drawn: FaceDrawn) -> some View {
        FaceSectionView(drawn: drawn, host: host, session: session, focus: $focus).equatable()
    }

    private func move(_ item: FaceItemID, _ direction: Int) {
        let outline = self.outline
        let drawn = page == nil ? outline.all : outline.tools + outline.all.filter { $0.section.tools != true }
        let rows = drawn.flatMap(\.order).filter { !stripHidden.contains($0) }
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex(of: item)
        let next = index.map { min(max($0 + direction, 0), rows.count - 1) } ?? 0
        show(.row(rows[next]))
    }

    private static var typing: Bool {
        #if os(macOS)
        NSApp.keyWindow?.firstResponder is NSText
        #else
        false
        #endif
    }

    private func restore(_ target: FaceFocus?) {
        guard let target else { return }
        session.record.focus = target
        if let item = target.item, !session.mounts(item) {
            if host.marks.seeking { session.awaitedFocus = target }
        } else { focus = target }
    }

    private func show(_ target: FaceFocus?) {
        if let target, let item = target.item, let scroll = host.scroll, !inList, !session.mounts(item) {
            host.marks.rest()
            session.awaitedFocus = target
            scroll(item)
        } else {
            focus = target
        }
    }

    private func reconcile(_ old: [FaceItemID], _ order: [FaceItemID], in outline: Outline) {
        let new = Set(order)
        guard let selected = session.selection, old.contains(selected), !new.contains(selected) else { return }
        guard session.filter.isEmpty || focus?.item == selected else { return }
        let index = old.firstIndex(of: selected) ?? 0
        let next = old.dropFirst(index + 1).first { new.contains($0) } ?? order.first
        session.selection = next
        if session.record.focus?.item == selected { session.record.focus = next.map(FaceFocus.row) }
        if focus?.item == selected { show(next.map(FaceFocus.row)) }
        if let next, let title = outline.all.flatMap(\.lines).first(where: { $0.id == next })?.row.title {
            AccessibilityNotification.Announcement(title).post()
        }
    }
}

#if os(macOS)
extension EnvironmentValues {
    @Entry var faceInlineTextSelection = false
}
#endif

enum FaceTime {
    static func short(_ iso: String) -> String? {
        guard let date = UserDisplayFormatters.parseISOTimestamp(iso) else { return nil }
        return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day())
    }
}

struct FaceColumnRun: Identifiable {
    let id: String
    let sections: [FaceDrawn]
    var folds = false

    static func runs(_ sections: [FaceDrawn], foldsTogether: Bool = false) -> [FaceColumnRun] {
        var groups: [(sections: [FaceDrawn], folds: Bool)] = []
        for drawn in sections {
            let section = drawn.section
            let folds = foldsTogether && section.beside == nil && section.folded == true
            if let beside = section.beside, drawn.open, var last = groups.popLast() {
                if last.sections.last?.section.beside == beside { last.sections.append(drawn); groups.append(last) }
                else { groups.append(last); groups.append(([drawn], false)) }
            } else if folds, var last = groups.popLast() {
                if last.folds { last.sections.append(drawn); groups.append(last) }
                else { groups.append(last); groups.append(([drawn], true)) }
            } else { groups.append(([drawn], folds)) }
        }
        return groups.compactMap { group in group.sections.first.map { FaceColumnRun(id: $0.id, sections: group.sections, folds: group.folds) } }
    }
}

struct FaceSpan: LayoutValueKey {
    static let defaultValue = 1
}

struct FaceColumns: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat? = nil
    var columns: Int? = nil
    static let readable: CGFloat = 260
    static let narrowest: CGFloat = 220

    struct Cache {
        var width: CGFloat?
        var frames: [CGRect] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let width = proposal.width, width.isFinite else {
            let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
            if let columns, columns > 1 {
                let whole = (sizes.map(\.width).max() ?? 0) * CGFloat(columns) + spacing * CGFloat(columns - 1)
                return CGSize(width: whole, height: frames(whole, subviews, &cache).map(\.maxY).max() ?? 0)
            }
            let gaps = (lineSpacing ?? spacing) * CGFloat(max(0, sizes.count - 1))
            return CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).reduce(0, +) + gaps)
        }
        return CGSize(width: width, height: frames(width, subviews, &cache).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews, &cache)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews, _ cache: inout Cache) -> [CGRect] {
        if cache.width == width { return cache.frames }
        let measured = frames(width, subviews)
        cache = Cache(width: width, frames: measured)
        return measured
    }

    private static func shape(_ width: CGFloat, spacing: CGFloat, columns: Int?, count: Int) -> (across: Int, column: CGFloat) {
        let across: Int
        if let columns {
            across = width.isFinite && width >= CGFloat(columns) * narrowest ? max(1, columns) : 1
        } else {
            let room = width.isFinite ? ((width + spacing) / (readable + spacing)).rounded(.down) : 1
            across = Int(min(CGFloat(max(1, count)), max(1, room)))
        }
        return (across, max(0, (width - spacing * CGFloat(across - 1)) / CGFloat(across)))
    }

    static func width(of span: Int = 1, in width: CGFloat, spacing: CGFloat, columns: Int? = nil, count: Int = 1) -> CGFloat {
        guard width > 0 else { return 0 }
        let fit = shape(width, spacing: spacing, columns: columns, count: count)
        let wide = CGFloat(min(max(1, span), fit.across))
        return fit.column * wide + spacing * (wide - 1)
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        let (across, column) = Self.shape(width, spacing: spacing, columns: columns, count: subviews.count)
        var frames: [CGRect] = []
        var y: CGFloat = 0, tallest: CGFloat = 0, place = 0, row = 0
        for view in subviews {
            let span = min(max(1, view[FaceSpan.self]), across)
            if place > 0, place + span > across { level(&frames, from: row, to: tallest); row = frames.count; y += tallest + (lineSpacing ?? spacing); tallest = 0; place = 0 }
            let wide = column * CGFloat(span) + spacing * CGFloat(span - 1)
            let height = view.sizeThatFits(ProposedViewSize(width: wide, height: nil)).height
            frames.append(CGRect(x: CGFloat(place) * (column + spacing), y: y, width: wide, height: height))
            tallest = max(tallest, height)
            place += span
        }
        level(&frames, from: row, to: tallest)
        return frames
    }

    private func level(_ frames: inout [CGRect], from row: Int, to height: CGFloat) {
        for index in row..<frames.count { frames[index].size.height = height }
    }
}

struct FaceListEdge: ViewModifier {
    @Environment(\.faceListWidth) private var listWidth
    @Environment(\.faceListColumnWidth) private var listColumnWidth

    func body(content: Content) -> some View {
        #if os(macOS)
        if listWidth != nil, let columnWidth = listColumnWidth {
            content
                .padding(.horizontal, NativeAgentSpacing.pageInset)
                .padding(.vertical, NativeAgentSpacing.xs)
                .frame(maxWidth: columnWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .inPageRoom()
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

struct FaceFlowLine: LayoutValueKey {
    static let defaultValue = false
}

struct FaceFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let lineProposal = width.isFinite ? ProposedViewSize(width: width, height: nil) : .unspecified
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let full = view[FaceFlowLine.self]
            let size = full ? view.sizeThatFits(lineProposal) : Self.size(of: view, within: width)
            if x > 0, full || x + size.width > width { y += line + spacing; x = 0; line = 0 }
            if full {
                y += size.height + spacing; widest = max(widest, size.width); x = 0; line = 0
            } else {
                x += size.width + spacing; line = max(line, size.height); widest = max(widest, x - spacing)
            }
        }
        let total = line > 0 ? y + line : max(0, y - spacing)
        return CGSize(width: min(widest, width), height: total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let full = view[FaceFlowLine.self]
            let size = full ? view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)) : Self.size(of: view, within: bounds.width)
            if x > bounds.minX, full || x + size.width > bounds.maxX { y += line + spacing; x = bounds.minX; line = 0 }
            if full {
                view.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: size.height))
                y += size.height + spacing; x = bounds.minX; line = 0
            } else {
                view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing; line = max(line, size.height)
            }
        }
    }

    private static func size(of view: LayoutSubview, within width: CGFloat) -> CGSize {
        let ideal = view.sizeThatFits(.unspecified)
        return ideal.width <= width ? ideal : view.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }
}
