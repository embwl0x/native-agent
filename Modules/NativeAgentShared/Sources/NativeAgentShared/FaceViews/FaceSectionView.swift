import SwiftUI
// Blueprint: | `FaceSectionView.swift` | Shared face sections in native lists or door-supplied cards (a protected form whose host draws its actions draws bare, on the host's own ground), drawn from its `FaceDrawn` and skipped while that is the one it drew, a folded section's header the shared `FaceFoldRow`, a heading and footer stepped in by the door's heading inset and set apart from their content by its heading gap and, where the door sets one section gap, padded by its row insets when a section opens or closes on them; every title in a section where a row unfolds starting at one edge, and what a row unfolds standing under its title; its rows in a lazy stack where the scroll that holds the page reveals a row by its item (`faceScroll`), so a row off screen is neither built nor measured, each row and block built saying where it stands (`FaceMark`) and coming and going as `FacePassage` says; a canvas's asks tap through only at the Mac, an ask's failure in the door's outcome ink (`Inks.outcome`) in the house look and its bad ink elsewhere; a view, like a leaf, is drawn by the door that can draw it; on a page drawn in the house look a section `FaceFence.keepsMain` keeps is drawn as before, and otherwise a glyph every row of a named group shares, none of them carrying state, is left out (the heading already says it) and a list's headings and a flow sit on the heading inset (`look`), and only a section `FaceFence.staysPut` does not hold hands a flow of single-action rows to `FaceToolStrip` (`moves`); where a search follows its collection (`faceFollowsMore`) or the collection itself says it reads on (`more.follows`) the next part is read as the end comes into view, and a part that failed offers Try again |

struct FaceSectionView: View, Equatable {
    let drawn: FaceDrawn
    let host: FaceHost
    let session: FacePageSession
    let focus: FocusState<FaceFocus?>.Binding
    private var section: PartFace.Section { drawn.section }
    private var collection: PartFace.Section? { drawn.source }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.drawn == rhs.drawn && lhs.host === rhs.host && lhs.session === rhs.session && !rhs.drawn.usesLeaf
    }

    private var inList: Bool { listWidth != nil }
    @Environment(\.faceSecondaryInk) private var quiet
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecretForm) private var secretForm
    @Environment(\.faceListWidth) private var listWidth
    @Environment(\.faceListColumnWidth) private var listColumnWidth
    @Environment(\.facePageKit) private var pageKit
    @Environment(\.faceScroll) private var scroll
    @Environment(\.findMarks) private var marks
    @Environment(\.faceLights) private var lights
    @Environment(\.faceFollowsMore) private var searching
    @State private var endInView = false
    private var look: Bool { pageKit && !FaceFence.keepsMain(section) }
    private var moves: Bool { look && !FaceFence.staysPut(section) }

    private var unfolded: Bool { drawn.open }
    private var filledInList: Bool { section.filled == true }
    private var leadsWithWords: Bool { section.folded != true && section.title?.isEmpty == false }
    private var endsWithWords: Bool { unfolded && (section.footer?.isEmpty == false || continues) }

    private var continues: Bool {
        guard let collection else { return false }
        let held = session.collections.collections[collection.id]
        return section.more != nil || held?.failure != nil || held?.cancelled == true || held?.task != nil
    }
    var body: some View {
        if inList {
            #if os(macOS)
            if listColumnWidth != nil {
                Section {
                    if section.folded == true { listRow(foldHeader, filled: filledInList) }
                    else { heading }
                    if unfolded { sectionContent; continuation; footer }
                }
                .listSectionSeparator(.hidden)
            } else {
                standardListSection
            }
            #else
            standardListSection
            #endif
        } else {
            VStack(alignment: .leading, spacing: style.headingGap) {
                if section.folded == true { foldHeader.modifier(FaceCard()) } else { heading }
                if unfolded {
                    content
                    continuation
                    footer
                }
            }
            .padding(.top, style.gap != nil && leadsWithWords ? style.insets.top : 0)
            .padding(.bottom, style.gap != nil && endsWithWords ? style.insets.bottom : 0)
        }
    }

    private var standardListSection: some View {
        Section {
            if section.folded == true { listRow(foldHeader, filled: filledInList) }
            if unfolded { sectionContent; continuation }
        } header: {
            if section.folded != true { heading }
        } footer: {
            if unfolded { footer }
        }
    }

    @ViewBuilder private var heading: some View {
        if let title = section.title, !title.isEmpty {
            let label = FaceWords(words: title, named: section.named, field: "title").textCase(.uppercase).font(.caption.weight(.semibold)).tracking(0.6)
                .foregroundStyle(quiet.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
            if inList { label.padding(.leading, look ? style.headingInset : 0).modifier(FaceListEdge()) }
            else { label.padding(.leading, style.headingInset) }
        }
    }

    @ViewBuilder private var footer: some View {
        if let footer = section.footer, !footer.isEmpty {
            let label = FaceWords(words: footer, named: section.named, field: "footer").font(.footnote).foregroundStyle(quiet.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity, alignment: .leading)
            if inList { label.padding(.leading, look ? style.headingInset : 0).modifier(FaceListEdge()) }
            else { label.padding(.leading, style.headingInset) }
        }
    }

    @ViewBuilder private func listRow<V: View>(_ content: V, filled: Bool = false, padded: Bool = true) -> some View {
        #if os(macOS)
        if let columnWidth = listColumnWidth {
            content
                .padding(padded ? style.insets : EdgeInsets())
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(filled ? style.groupSurface : Color.clear)
                .padding(.horizontal, NativeAgentSpacing.pageInset)
                .frame(maxWidth: columnWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .inPageRoom()
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } else {
            content
                .listRowInsets(padded ? style.insets : EdgeInsets())
                .listRowBackground(filled ? style.groupSurface : Color.clear)
        }
        #else
        if padded { content.listRowInsets(style.insets) } else { content }
        #endif
    }

    private var foldHeader: some View {
        FaceFoldRow(title: section.title ?? "", open: unfolded) { session[open: .section(section.id)].toggle() }
    }

    @ViewBuilder private var content: some View {
        if let block = section.block, block.protected == true, secretForm?.hostsActions == true {
            blockView(block)
        } else if let block = section.block {
            if scroll != nil {
                blockView(block).modifier(FaceNamedBlock(name: block.about)).modifier(FaceCard())
                    .modifier(FaceMark(item: FaceItemID(section: section.id, row: block.key, block: true), marks: host.marks))
            } else {
                blockView(block).modifier(FaceNamedBlock(name: block.about)).modifier(FaceCard())
            }
        } else {
        switch section.style ?? .list {
        case .flow:
            if moves, let tools = self.tools {
                FaceToolStrip(tools: tools, lead: tools.first { tool in (tool.row.actions ?? []).contains { $0.role == .primary } }?.id,
                              cancel: host.door.cancellationLabel, focus: focus, move: { host.move($0, $1) }, cell: { row, leads in pillView(row, leads: leads) })
                    .padding(.leading, style.headingInset)
                    .scrollTargetLayout()
            } else {
                FaceFlow(spacing: NativeAgentSpacing.sm) {
                    rows
                    FaceRowNote(rows: section.rows).layoutValue(key: FaceFlowLine.self, value: true)
                }.padding(.leading, look ? style.headingInset : 0).scrollTargetLayout()
            }
        case .note, .timeline:
            rowStack
        case .waiting, .list, .values:
            rowStack.modifier(FaceCard())
        }
        }
    }

    @ViewBuilder private var rowStack: some View {
        if scroll != nil {
            LazyVStack(alignment: .leading, spacing: 0) { rows }.scrollTargetLayout()
        } else {
            VStack(alignment: .leading, spacing: 0) { rows }.scrollTargetLayout()
        }
    }

    @ViewBuilder private var sectionContent: some View {
        if let block = section.block { listRow(blockView(block).modifier(FaceNamedBlock(name: block.about)), filled: filledInList, padded: false) }
        else { rows }
    }

    @ViewBuilder private var rows: some View {
        let columns = groupColumns
        let shared = sharedGlyphs
        let unfolds = section.style != .flow && section.rows.contains(where: \.unfolds)
        let last = drawn.lines.last?.id
        ForEach(drawn.lines) { line in
            let leading = CGFloat(line.depth) * FaceRowPlan.glyph
            let row = rowView(line, leading: leading, connectsTimeline: section.style == .timeline && last != line.id, columns: columns,
                              showsSymbol: !shared.contains(line.row.id), unfolds: unfolds).padding(.leading, leading)
            if inList {
                listRow(Group {
                    if let listWidth { row.modifier(FaceListWidthProbe(list: listWidth)) } else { row }
                }, filled: filledInList).id(line.id)
            } else if scroll != nil {
                row.geometryGroup().modifier(FaceMark(item: line.id, marks: host.marks)).transition(FacePassage(item: line.id, host: host))
            } else {
                row.id(line.id)
            }
            if line.row.expands == true, session[open: .row(line.id)] {
                if inList { demanded(line.row) }
                else { demanded(line.row).layoutValue(key: FaceFlowLine.self, value: true) }
            }
        }
        if drawn.hidden > 0 {
            more("\(drawn.hidden) more", symbol: "chevron.down", open: true)
        } else if session.cutsRows, session[open: .more(section.id)], section.rows.count > FaceDrawing.foldAfter + 2 {
            more("Show fewer", symbol: "chevron.up", open: false)
        }
    }

    @ViewBuilder private func more(_ words: String, symbol: String, open: Bool) -> some View {
        let line = foldLine(words, symbol: symbol) {
            if !open {
                let kept = Set(section.rows.prefix(FaceDrawing.foldAfter).flatMap(\.descendants).map(\.id))
                if let anchor = session.scrollAnchor, anchor.section == section.id, !kept.contains(anchor.row) { session.scrollAnchor = nil }
                if let selected = session.selection, selected.section == section.id, !kept.contains(selected.row) { session.selection = nil }
            }
            session[open: .more(section.id)] = open
        }
        if inList { listRow(line, filled: filledInList) } else { line }
    }

    private func foldLine(_ words: String, symbol: String, act: @escaping () -> Void) -> some View {
        let scope = (section.foldContext ?? section.title).flatMap { $0.isEmpty ? nil : $0 }
        return Button { NativeAgentMotion.show(.moved, act) } label: {
            HStack(spacing: NativeAgentSpacing.xs) {
                Image(systemName: symbol).font(.caption2.weight(.semibold))
                Text(words)
            }
            .font(style.detail).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: max(0, style.minimumHeight - style.insets.top - style.insets.bottom), alignment: .leading)
            .padding(inList ? EdgeInsets() : style.insets)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(scope.map { words + ", " + $0 } ?? words))
    }

    private func item(_ row: PartFace.Row) -> FaceItemID { .init(section: section.id, row: row.id) }

    @ViewBuilder private func blockView(_ block: PartFace.Block) -> some View {
        if block.kind == "form" {
            FaceFormBlock(block: block, section: section.id, session: session, host: host)
        } else if block.kind == "chart", let chart = block.chart {
            if chart.handled {
                let controls = FaceCanvasControls(session: session, door: host.door)
                let grips = (chart.references ?? []).compactMap(\.grip)
                VStack(alignment: .leading, spacing: 4) {
                    FaceChartRules(chart: chart, key: block.key, controls: controls)
                    issues(grips.filter(\.alone).map { controls.item($0) })
                }
            } else { FaceChartView(chart: chart, drawing: block.key) }
        } else if block.kind == "canvas", let canvas = block.canvas {
            canvasView(block, canvas)
        } else if block.kind == "stat", let stat = block.stat {
            FaceStatView(stat: stat).id(block.key)
        } else if block.kind == "gauge", let gauge = block.gauge {
            FaceGaugeView(gauge: gauge)
        } else if block.kind == "table", let table = block.table {
            FaceStatusTableView(table: table)
        } else if block.kind == "timeline", let timeline = block.timeline {
            FaceTimelineView(timeline: timeline)
        } else if block.kind == "leaf" || block.kind == "view" {
            if let leaf = host.leaf { leaf(block) }
            else { Text(block.leafWords ?? block.view?.alt ?? PartFace.Block.updateNote).foregroundStyle(.secondary) }
        } else { FaceDocumentBlock(block: block, session: session, door: host.door) }
    }

    @ViewBuilder private func canvasView(_ block: PartFace.Block, _ canvas: PartFace.Canvas) -> some View {
        let item = FaceItemID(section: section.id, row: block.key, block: true)
        let asks = canvas.asking && FaceView.door == "mac"
        let controls = canvas.handled ? FaceCanvasControls(session: session, door: host.door) : nil
        let items = (asks ? [item] : []) + (controls?.alone(canvas) ?? [])
        VStack(alignment: .leading, spacing: 4) {
            FaceCanvasView(canvas: canvas, ask: asks ? { call in
                session.submit(item, row: block.key, action: PartFace.Ask.action, value: nil, call: call, door: host.door)
            } : nil, asking: asks && session.held(item), controls: controls)
            if canvas.asking, !asks { Text("Runs on your Mac").font(style.detail).foregroundStyle(.secondary).padding(style.insets) }
            issues(items)
        }
    }

    @ViewBuilder private func issues(_ items: [FaceItemID]) -> some View {
        if let unsure = items.first(where: { session.unsure($0) != nil }) {
            HStack(spacing: NativeAgentSpacing.sm) {
                if let words = session.unsure(unsure)?.said() { Text(words).font(style.detail).foregroundStyle(style.inks.trouble) }
                Button("Check") { session.check(unsure, door: host.door) }.buttonStyle(FaceActionButtonStyle(fill: nil))
            }.padding(style.insets)
        } else if let failure = items.lazy.compactMap({ session.trouble($0) }).first {
            Text(failure.localizedDescription).font(style.detail).foregroundStyle(look ? style.inks.outcome(failure.effects) : style.inks.bad).padding(style.insets)
        }
    }

    @ViewBuilder private func demanded(_ row: PartFace.Row) -> some View {
        if let reading = session.collections.items[row.id] {
            if let shown = reading.reading {
                AnyView(FaceView(face: shown.face, door: shown.scoped,
                                 session: session.children.page(section.id + "/" + row.id), leaf: host.leaf))
            } else {
                let status = Group {
                    if reading.failure != nil || reading.cancelled {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let failure = reading.failure { Text(failure).foregroundStyle(style.inks.bad).textSelection(.enabled) }
                            else { Text("Stopped waiting for " + row.title + ".").foregroundStyle(.secondary) }
                            Button("Try again") { session.collections.again(row.id) }.faceQuietButton()
                        }
                    } else { FaceWaitingLine(words: "Waiting on " + row.title + "…", cancel: { session.collections.cancel(row.id) }) }
                }
                if inList { listRow(status, filled: filledInList) } else { status }
            }
        } else {
            let status = FaceWaitingLine(words: "Waiting on " + row.title + "…")
            if inList { listRow(status, filled: filledInList) } else { status }
        }
    }

    @ViewBuilder private var continuation: some View {
        if let collection, continues {
            let held = session.collections.collections[collection.id]
            let follows = searching ?? (section.more?.follows == true ? "Reading on…" : nil)
            let content = VStack(alignment: .leading, spacing: 6) {
                if let total = section.more?.total { Text("Showing \(section.rows.count) of \(total)").font(style.detail).foregroundStyle(.secondary) }
                if let failure = held?.failure { Text(failure).foregroundStyle(style.inks.bad).textSelection(.enabled) }
                if held?.cancelled == true { Text("Stopped waiting for this collection.").foregroundStyle(.secondary) }
                if held?.task != nil {
                    FaceWaitingLine(words: follows ?? "Waiting on more rows…", cancel: { session.collections.cancel(collection.id) })
                } else if section.more != nil {
                    Button(held?.failure == nil ? "Read more" : "Try again") { session.collections.more(collection, anchor: session.scrollAnchor?.row, door: host.door) }
                        .faceQuietButton()
                }
            }
            let followed = content
                .onScrollVisibilityChange(threshold: 0.05) { endInView = $0 }
                .onChange(of: Reached(end: endInView && drawn.hidden == 0, more: held?.task == nil ? section.more?.next : nil)) { _, now in
                    if follows != nil, now.end, now.more != nil { session.collections.follow(collection, door: host.door) }
                }
            if inList { listRow(followed, filled: filledInList) } else { followed }
        }
    }

    private struct Reached: Equatable {
        let end: Bool
        let more: String?
    }

    private func rowView(_ line: FaceLine, leading: CGFloat, connectsTimeline: Bool, columns: [PartFace.Row], showsSymbol: Bool,
                         unfolds: Bool) -> some View {
        FaceRowView(row: line.row, item: line.id, host: host, scope: scope(line.row), session: session, focus: focus,
                    sectionStyle: section.style ?? .list,
                    waiting: (section.style == .waiting && section.rows.first?.id == line.row.id) || line.row.running == true,
                    connectsTimeline: connectsTimeline, columns: columns, leading: leading, showsSymbol: showsSymbol, unfolds: unfolds,
                    found: line.found)
            .equatable()
            .environment(\.facePageKit, look)
            .environment(\.faceFinds, drawn.finds.isEmpty ? lights : drawn.finds)
            .environment(\.findMarks, marks?.on(line.id))
    }

    private var sharedGlyphs: Set<String> {
        guard look else { return [] }
        var shared: Set<String> = []
        func walk(_ siblings: [PartFace.Row], named: Bool) {
            let glyphs = Set(siblings.map { $0.symbol ?? "" })
            let plain = siblings.allSatisfy { $0.tone == nil || $0.tone == .plain || $0.tone == .quiet }
            if named, siblings.count > 1, glyphs.count == 1, glyphs.first?.isEmpty == false, plain {
                shared.formUnion(siblings.map(\.id))
            }
            for row in siblings { if let rows = row.rows { walk(rows, named: !row.title.isEmpty) } }
        }
        walk(section.rows, named: section.title?.isEmpty == false)
        return shared
    }

    private var tools: [FaceToolStrip.Tool]? {
        guard !inList, section.rows.count > 1, drawn.hidden == 0 else { return nil }
        let fits = section.rows.allSatisfy { row in
            row.control == nil && row.group.isEmpty && !row.unfolds && row.ask == nil
                && (row.actions ?? []).count <= 1 && (row.open != nil || (row.actions ?? []).count == 1)
                && (row.actions ?? []).allSatisfy { $0.role != .destructive && $0.confirm == nil } && FaceFence.capsule(row, row.actions ?? [])
        }
        return fits ? section.rows.map(tool) : nil
    }

    private func tool(_ row: PartFace.Row) -> FaceToolStrip.Tool {
        let item = self.item(row)
        let scope = scope(row)
        func open(_ link: String) {
            session.touch(item)
            host.door(scope).open(link)
        }
        let operation = session.operation(for: item.stateKey)
        let outcome = operation?.checking == true ? nil : operation?.outcome
        var entries: [FaceToolStrip.Entry] = []
        if let link = row.open { entries.append(.init(id: "link:" + row.id, title: row.title, enabled: true) { open(link) }) }
        if let action = row.actions?.first {
            entries.append(.init(id: "act:" + row.id, title: row.open == nil ? row.title : row.title + " — " + action.label,
                                 enabled: action.unavailable == nil && !session.held(item)) {
                if let link = action.open { open(link) }
                else {
                    session.submit(item, row: row.id, action: action.id, value: nil, call: action.call, door: host.door(scope))
                }
            })
        }
        return .init(row: row, item: item, running: operation != nil && (operation?.outcome == nil || operation?.checking == true),
                     settled: session[row: item.stateKey]?.refusal != nil || outcome?.failure != nil || outcome?.unresolved == true
                         || outcome?.undo != nil || row.actions?.first?.unavailable != nil,
                     entries: entries)
    }

    private func pillView(_ row: PartFace.Row, leads: Bool) -> FaceRowView {
        FaceRowView(row: row, item: item(row), host: host, scope: scope(row), session: session, focus: focus, sectionStyle: .flow,
                    waiting: false, connectsTimeline: false, leadsStrip: leads)
    }

    private var groupColumns: [PartFace.Row] {
        var columns: [PartFace.Row] = []
        for group in section.rows.flatMap(\.lineRows).map(\.group) where !group.isEmpty {
            var place = 0
            for child in group {
                if let at = columns.firstIndex(where: { $0.title == child.title }) { place = at + 1 }
                else { columns.insert(child, at: place); place += 1 }
            }
        }
        return columns
    }

    private func scope(_ row: PartFace.Row) -> String? {
        collection.flatMap { session.collections.scope(section: $0, row: row.id) }
    }
}
