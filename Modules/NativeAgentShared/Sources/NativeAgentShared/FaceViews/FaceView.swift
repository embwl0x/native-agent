import SwiftUI
import Accessibility
import Foundation
// Blueprint: | `FaceView.swift` | Shared page renderer, adaptive sections, the face's columns and folded runs on the door's one section gap (across and down alike as seen), the face's one shared chart cursor (`FaceChartLinks`) handed to its charts, its sections drawn once per posted value (`FaceDrawing`, by equal sections; a paged collection drawn from what the session holds), the page's drawing (its drawn sections and its controls' widths, a control's width let go when its row no longer holds one) held by the page's sessions across visits so a page shown again reuses what it drew, the width its sessions last measured (`FaceColumn`) the one a page starts from, columns measured once per width, and keyboard row navigation over the rows drawn (a tool strip's hidden rows skipped; where the scroll that holds the page reveals a row by its item (`faceScroll`), a move or a moved selection to a row not built yet asks it to reveal the row and holds the focus in the session until the row is built); the page's own title and line on the door's page type, a line with no title above it in the door's detail type; in a list it is the list's own rows, its title, filter and sections handed to the list with nothing around them (no scroll reader, no stack), so the list lays out and scrolls each row |

public struct FaceView: View {
    public let face: PartFace
    public let levers: [PartFace.Section]
    public let words: String?
    public let keyed: [PartFace.Section]
    private let adapter: any FaceDoor
    private let leaf: ((PartFace.Block) -> AnyView)?
    private let rowFilter: ((PartFace.Row) -> Bool)?
    private let inline: Bool
    private let filters: Bool
    @State private var localSession: FacePageSession
    private let retainedSession: FacePageSession?
    private var session: FacePageSession { retainedSession ?? localSession }
    @State private var viewer = UUID()
    @State private var chartLinks = FaceChartLinks()
    @FocusState private var focus: FaceFocus?
    @State private var stripHidden: Set<FaceItemID> = []
    @Environment(\.faceListWidth) private var listWidth
    @Environment(\.faceScroll) private var scroll
    private var inList: Bool { listWidth != nil }
    private var drawing: FaceDrawing { session.drawing }
    @Environment(\.faceHoldsDocuments) private var holdsDocuments
    @Environment(\.faceStyle) private var style

    public init(face: PartFace, levers: [PartFace.Section] = [], words: String? = nil, keyed: [PartFace.Section] = [],
                door: any FaceDoor, session: FacePageSession, retaining: Bool = true, inline: Bool = false,
                leaf: ((PartFace.Block) -> AnyView)? = nil, rowFilter: ((PartFace.Row) -> Bool)? = nil, filters: Bool = true) {
        self.face = face
        self.levers = levers
        self.words = words
        self.keyed = keyed
        adapter = door
        self.leaf = leaf
        self.rowFilter = rowFilter
        self.inline = inline
        self.filters = filters
        retainedSession = retaining ? session : nil
        _localSession = State(initialValue: session)
    }

    public init(snapshot: PartFaceSnapshot, title: String, header: Bool = true, door: any FaceDoor, session: FacePageSession,
                retaining: Bool = true, leaf: ((PartFace.Block) -> AnyView)? = nil) {
        let drawn = snapshot.drawnFace
        let face = drawn ?? PartFace(sections: [])
        self.init(face: header ? face : PartFace(sections: face.sections, detail: face.detail, columns: face.columns),
                  levers: snapshot.drawnLevers,
                  words: drawn == nil ? snapshot.error?.message ?? title + " is " + snapshot.status.rawValue + "." : nil,
                  keyed: drawn == nil ? snapshot.drawnKeyLevers : [], door: door, session: session, retaining: retaining, leaf: leaf)
    }

    #if os(iOS)
    public static let door = "phone"
    #else
    public static let door = "mac"
    #endif

    static func drawnID(_ section: PartFace.Section, scope: String) -> String { scope + ":" + section.id }

    static func shown(_ section: PartFace.Section, as source: PartFace.Section, scope: String) -> PartFace.Section? {
        var drawn = section.drawn(on: door)
        drawn.id = drawnID(source, scope: scope)
        return drawn.block != nil || !drawn.rows.isEmpty || drawn.more != nil || drawn.footer?.isEmpty == false ? drawn : nil
    }

    private func shown(_ sections: [PartFace.Section], scope: String) -> [PartFace.Section] {
        zip(sections, drawing.drawn(sections, scope: scope)).compactMap { section, drawn in
            section.more == nil ? drawn : Self.shown(session.collections.section(section), as: section, scope: scope)
        }
    }

    private var sections: [PartFace.Section] {
        shown(levers, scope: "levers") + shown(keyed, scope: "keyed") + shown(face.sections, scope: "face")
    }

    private var collectionSources: [PartFace.Section] {
        (levers + keyed + face.sections).filter { $0.more != nil }
    }

    private func itemDemands(in sections: [PartFace.Section]) -> [FaceReadRequest] {
        sections.flatMap { section in
            session.visibleRows(section).compactMap { entry in
                let row = entry.row
                guard row.expands == true, session[open: .row(.init(section: section.id, row: row.id))] else { return nil }
                return FaceReadRequest(id: viewer, key: row.id, expectedCall: row.read, revision: section.revision)
            }
        }
    }

    private func itemDoor(_ request: FaceReadRequest) -> any FaceDoor {
        for source in collectionSources where session.collections.section(source).allRows.contains(where: { $0.id == request.key }) {
            if let scope = session.collections.scope(section: source, row: request.key) { return adapter.scoped(to: scope) }
        }
        return adapter
    }

    private func controls(in sections: [PartFace.Section]) -> [FaceItemID] {
        sections.filter { $0.block == nil }.flatMap { section in
            session.visibleRows(section).map(\.row).filter { $0.control != nil }.map { FaceItemID(section: section.id, row: $0.id) }
        }
    }

    private func documents(in sections: [PartFace.Section]) -> [PartFace.Block] {
        sections.filter { $0.folded != true || session[open: .section($0.id)] }.compactMap(\.block)
            .filter { $0.kind == "document" && $0.text == nil }
            .map { PartFace.Block(key: $0.key, read: $0.read, revision: $0.revision) }
    }

    private func visibleRows(in sections: [PartFace.Section]) -> [FaceItemID] {
        sections.flatMap { section in
            if section.block != nil { return [FaceItemID]() }
            if section.folded == true && !session[open: .section(section.id)] { return [FaceItemID]() }
            return session.visibleRows(filtered(section)).map { FaceItemID(section: section.id, row: $0.row.id) }.filter { !stripHidden.contains($0) }
        }
    }

    private func filtered(_ section: PartFace.Section) -> PartFace.Section {
        var result = section
        if let rowFilter, section.id == "face:" + (face.detail?.of ?? "") { result.rows = result.rows.filter(rowFilter) }
        if filters, face.detail == nil || section.id == "face:" + (face.detail?.of ?? "") {
            result.rows = result.rows.filter(session.matchesFilter)
        }
        return result
    }

    private var sectionFilter: String? { face.sections.compactMap(\.filter).first }
    private var searchableOwnsFilter: Bool {
        #if os(macOS)
        false
        #else
        inList && sectionFilter != nil
        #endif
    }

    public var body: some View {
        #if os(macOS)
        if inList { pageContent }
        else {
            ScrollViewReader { reader in
                pageContent.onChange(of: focus) { _, next in
                    guard let item = next?.item else { return }
                    if let scroll { scroll(item) } else { reader.scrollTo(item) }
                }
            }
        }
        #else
        if filters, searchableOwnsFilter, let prompt = sectionFilter {
            pageContent.searchable(text: Binding(get: { session.filter }, set: { session.filter = $0 }), prompt: Text(prompt))
        }
        else { pageContent }
        #endif
    }

    private var pageContent: some View {
        let shownLevers = shown(levers, scope: "levers")
        let shownKeyed = shown(keyed, scope: "keyed")
        let shownFace = shown(face.sections, scope: "face")
        let allSections = shownLevers + shownKeyed + shownFace
        let sources = collectionSources
        let currentVisibleRows = visibleRows(in: allSections)
        let currentItemDemands = itemDemands(in: allSections)
        let currentDocuments = holdsDocuments ? documents(in: allSections) : []
        let currentControls = controls(in: allSections)
        return Group {
            if inList {
                contents(levers: shownLevers, keyed: shownKeyed, face: shownFace, sources: sources)
            } else {
                VStack(alignment: .leading, spacing: style.stackGap) {
                    contents(levers: shownLevers, keyed: shownKeyed, face: shownFace, sources: sources)
                }
                    .modifier(FaceWidth(held: session))
                    .modifier(FaceDialogs())
            }
        }
        .environment(chartLinks)
        .onPreferenceChange(FaceStripHidden.self) { stripHidden = $0 }
        .onChange(of: currentVisibleRows) { old, _ in reconcile(old: old) }
        .onAppear {
            session.attach(viewer)
            holdDemands()
            holdDocuments()
        }
        .onChange(of: sources) { _, _ in holdDemands() }
        .onChange(of: currentItemDemands) { _, _ in holdDemands() }
        .onChange(of: holdsDocuments) { _, _ in holdDemands() }
        .onChange(of: currentDocuments) { _, _ in holdDocuments() }
        .onDisappear {
            if inline { session.inlineFocused = false }
            session.documents.release(viewer)
            session.collections.release(viewer)
            session.detach(viewer)
        }
        .onChange(of: currentControls) { _, _ in
            if case .control(let item)? = focus {
                let liveSections = sections
                if !controls(in: liveSections).contains(item), visibleRows(in: liveSections).contains(item) {
                    focus = .row(item)
                }
            }
        }
        .onChange(of: focus) { _, next in
            if next != nil { session.awaitedFocus = nil }
            if inline { session.inlineFocused = next != nil }
            if let item = next?.item { session.selection = item }
        }
        #if os(macOS)
        .environment(\.faceInlineTextSelection, inline)
        .background {
            if !inline && filters {
                Button("") { session.showsFilter = true; focus = .filter }
                    .keyboardShortcut("f", modifiers: .command).hidden().accessibilityHidden(true).faceInput()
            }
        }
        #endif
    }

    private func holdDemands() {
        session.collections.hold(holdsDocuments ? collectionSources : [], items: holdsDocuments ? itemDemands(in: sections) : [],
                                 by: viewer, door: adapter, anchor: session.scrollAnchor?.row, itemDoor: itemDoor)
    }

    private func holdDocuments() {
        session.documents.hold(holdsDocuments ? documents(in: sections) : [], by: viewer, door: adapter)
    }

    @ViewBuilder private func contents(levers: [PartFace.Section], keyed: [PartFace.Section],
                                       face shownFace: [PartFace.Section], sources: [PartFace.Section]) -> some View {
        if face.title?.isEmpty == false || face.line?.isEmpty == false {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                if let title = face.title, !title.isEmpty {
                    Text(title).font(style.pageTitle).accessibilityAddTraits(.isHeader)
                }
                if let line = face.line, !line.isEmpty {
                    Text(line).font(face.title?.isEmpty == false ? style.pageLine : style.detail).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(FaceListEdge())
        }
        if filters && !searchableOwnsFilter && (session.showsFilter || sectionFilter != nil) {
            FaceFieldInput.line("Filter", placeholder: sectionFilter ?? "Filter", text: Binding(get: { session.filter }, set: { session.filter = $0 }))
                .focused($focus, equals: .filter)
                .onKeyPress(.escape) { session.showsFilter = false; session.filter = ""; return .handled }
                .modifier(FaceListEdge())
        }
        sectionViews(levers, sources: sources)
        if let words, !words.isEmpty { Text(words).foregroundStyle(.secondary).textSelection(.enabled).modifier(FaceListEdge()) }
        sectionViews(keyed, sources: sources)
        sectionViews(shownFace, sources: sources, columns: face.columns ?? 1)
    }

    @ViewBuilder private func sectionViews(_ sections: [PartFace.Section], sources: [PartFace.Section], columns: Int = 1) -> some View {
        if inList {
            ForEach(sections) { sectionView($0, sources: sources) }
        } else if columns > 1 {
            FaceColumns(spacing: style.columnGap, lineSpacing: style.stackGap, columns: columns) {
                ForEach(sections) { section in
                    sectionView(section, sources: sources).environment(\.faceFillsRow, true).modifier(FaceWidth())
                        .layoutValue(key: FaceSpan.self, value: section.span ?? 1)
                }
            }
        } else {
            ForEach(FaceColumnRun.runs(sections, foldsTogether: style.foldGap != nil)) { run in
                if run.folds {
                    VStack(alignment: .leading, spacing: style.gap == nil ? style.foldGap ?? 0 : style.stackGap) { ForEach(run.sections) { sectionView($0, sources: sources) } }
                } else if run.sections.count > 1 {
                    FaceColumns(spacing: style.columnGap, lineSpacing: style.stackGap) { ForEach(run.sections) { sectionView($0, sources: sources).modifier(FaceWidth()) } }
                } else {
                    ForEach(run.sections) { sectionView($0, sources: sources) }
                }
            }
        }
    }

    private func sectionView(_ section: PartFace.Section, sources: [PartFace.Section]) -> some View {
        FaceSectionView(section: filtered(section), door: adapter, session: session, focus: $focus, move: move, leaf: leaf,
                        collection: sources.first { section.id == "face:" + $0.id
                            || section.id == "keyed:" + $0.id || section.id == "levers:" + $0.id })
    }

    private func move(_ item: FaceItemID, _ direction: Int) {
        let rows = visibleRows(in: sections)
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex(of: item)
        let next = index.map { min(max($0 + direction, 0), rows.count - 1) } ?? 0
        guard let item = rows.dropFirst(next).first else { return }
        show(item)
    }

    private func show(_ item: FaceItemID?) {
        if let item, let scroll, !inList, !session.mounts(item) {
            session.awaitedFocus = item
            scroll(item)
        } else {
            focus = item.map(FaceFocus.row)
        }
    }

    private func reconcile(old: [FaceItemID]) {
        let sections = self.sections
        let new = visibleRows(in: sections)
        guard let selected = session.selection, !new.contains(selected) else { return }
        let index = old.firstIndex(of: selected) ?? 0
        let next = old.dropFirst(index + 1).first { new.contains($0) } ?? new.first
        session.selection = next
        if focus?.item == selected { show(next) }
        if let next, let title = sections.first(where: { $0.id == next.section })?.allRows.first(where: { $0.id == next.row })?.title {
            AccessibilityNotification.Announcement(title).post()
        }
    }
}

#if os(macOS)
extension EnvironmentValues {
    @Entry var faceInlineTextSelection = false
}
#endif

public struct FaceScroll: Equatable {
    private let to: @MainActor (FaceItemID) -> Void

    public init(_ to: @escaping @MainActor (FaceItemID) -> Void) { self.to = to }

    @MainActor func callAsFunction(_ item: FaceItemID) { to(item) }

    public static func == (lhs: FaceScroll, rhs: FaceScroll) -> Bool { true }
}

public extension EnvironmentValues {
    @Entry var faceScroll: FaceScroll? = nil
}

enum FaceTime {
    static func short(_ iso: String) -> String? {
        guard let date = UserDisplayFormatters.parseISOTimestamp(iso) else { return nil }
        return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day())
    }
}

struct FaceColumnRun: Identifiable {
    let id: String
    let sections: [PartFace.Section]
    var folds = false

    static func runs(_ sections: [PartFace.Section], foldsTogether: Bool = false) -> [FaceColumnRun] {
        var groups: [(sections: [PartFace.Section], folds: Bool)] = []
        for section in sections {
            let folds = foldsTogether && section.beside == nil && section.folded == true
            if let beside = section.beside, var last = groups.popLast() {
                if last.sections.last?.beside == beside { last.sections.append(section); groups.append(last) }
                else { groups.append(last); groups.append(([section], false)) }
            } else if folds, var last = groups.popLast() {
                if last.folds { last.sections.append(section); groups.append(last) }
                else { groups.append(last); groups.append(([section], true)) }
            } else { groups.append(([section], folds)) }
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

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        let across: Int
        if let columns {
            across = width.isFinite && width >= CGFloat(columns) * Self.narrowest ? max(1, columns) : 1
        } else {
            let room = width.isFinite ? ((width + spacing) / (Self.readable + spacing)).rounded(.down) : 1
            across = Int(min(CGFloat(max(1, subviews.count)), max(1, room)))
        }
        let column = max(0, (width - spacing * CGFloat(across - 1)) / CGFloat(across))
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

@MainActor final class FaceColumn {
    var width: CGFloat = 0
}

@MainActor final class FaceDrawing {
    let column: FaceColumn
    var controlWidths: [String: CGFloat] = [:]
    private var held: [String: (sections: [PartFace.Section], drawn: [PartFace.Section?])] = [:]

    init(column: FaceColumn = FaceColumn()) { self.column = column }

    static func measures(_ row: PartFace.Row) -> Bool { row.control != nil || row.group.contains { $0.control != nil } }

    func drawn(_ sections: [PartFace.Section], scope: String) -> [PartFace.Section?] {
        if let held = held[scope], held.sections == sections { return held.drawn }
        let drawn = sections.map { $0.more == nil ? FaceView.shown($0, as: $0, scope: scope) : nil }
        held[scope] = (sections, drawn)
        keepWidths(of: zip(sections, drawn), scope: scope)
        return drawn
    }

    private func keepWidths(of sections: Zip2Sequence<[PartFace.Section], [PartFace.Section?]>, scope: String) {
        var measured: Set<String> = []
        var paged: [String] = []
        for (source, shown) in sections {
            if source.more != nil { paged.append(FaceView.drawnID(source, scope: scope) + "\u{0}") }
            for row in shown?.allRows ?? [] where Self.measures(row) {
                measured.insert(FaceItemID(section: FaceView.drawnID(source, scope: scope), row: row.id).stateKey)
            }
        }
        controlWidths = controlWidths.filter { key, _ in
            !key.hasPrefix(scope + ":") || measured.contains(key) || paged.contains { key.hasPrefix($0) }
        }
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
