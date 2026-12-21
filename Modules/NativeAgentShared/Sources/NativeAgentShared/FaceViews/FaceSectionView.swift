import SwiftUI
// Blueprint: | `FaceSectionView.swift` | Shared face sections in native lists or door-supplied cards (a protected form whose host draws its actions draws bare, on the host's own ground), a folded section's header the shared `FaceFoldRow`, a heading and footer stepped in by the door's heading inset and set apart from their content by its heading gap and, where the door sets one section gap, padded by its row insets when a section opens or closes on them; its rows in a lazy stack where the scroll that holds the page reveals a row by its item (`faceScroll`), so a row off screen is neither built nor measured; a canvas's asks tap through only at the Mac, an ask's failure in the door's outcome ink (`Inks.outcome`) in the house look and its bad ink elsewhere; a view, like a leaf, is drawn by the door that can draw it; on a page drawn in the house look a section `FaceFence.keepsMain` keeps is drawn as before, and otherwise a glyph every row of a named group shares, none of them carrying state, is left out (the heading already says it) and a list's headings and a flow sit on the heading inset (`look`), and only a section `FaceFence.staysPut` does not hold hands a flow of single-action rows to `FaceToolStrip` (`moves`) |

struct FaceSectionView: View {
    let section: PartFace.Section
    let door: any FaceDoor
    let session: FacePageSession
    let focus: FocusState<FaceFocus?>.Binding
    let move: (FaceItemID, Int) -> Void
    let leaf: ((PartFace.Block) -> AnyView)?
    var collection: PartFace.Section? = nil
    private var inList: Bool { listWidth != nil }
    @Environment(\.faceSecondaryInk) private var quiet
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecretForm) private var secretForm
    @Environment(\.faceListWidth) private var listWidth
    @Environment(\.faceListColumnWidth) private var listColumnWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.facePageKit) private var pageKit
    @Environment(\.facePageName) private var pageName
    @Environment(\.faceScroll) private var scroll
    private var look: Bool { pageKit && !FaceFence.keepsMain(section, page: pageName) }
    private var moves: Bool { look && !FaceFence.staysPut(section) }

    private var unfolded: Bool { section.folded != true || session[open: .section(section.id)] }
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
            let label = Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(0.6).foregroundStyle(quiet.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity, alignment: .leading)
            if inList { label.padding(.leading, look ? style.headingInset : 0).modifier(FaceListEdge()) }
            else { label.padding(.leading, style.headingInset) }
        }
    }

    @ViewBuilder private var footer: some View {
        if let footer = section.footer, !footer.isEmpty {
            let label = Text(footer).font(.footnote).foregroundStyle(quiet.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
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
            blockView(block).modifier(FaceCard())
        } else {
        switch section.style ?? .list {
        case .flow:
            if moves, let tools = self.tools {
                FaceToolStrip(tools: tools, lead: tools.first { tool in (tool.row.actions ?? []).contains { $0.role == .primary } }?.id,
                              cancel: door.cancellationLabel, focus: focus, move: move, cell: { row, leads in pillView(row, leads: leads) })
                    .padding(.leading, style.headingInset)
                    .scrollTargetLayout()
            } else {
                FaceFlow(spacing: NativeAgentSpacing.sm) { rows }.padding(.leading, look ? style.headingInset : 0).scrollTargetLayout()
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
        if let block = section.block { listRow(blockView(block), filled: filledInList, padded: false) }
        else { rows }
    }

    @ViewBuilder private var rows: some View {
        let expanded = session[open: .more(section.id)]
        let entries = flatRows
        let columns = groupColumns
        let shared = sharedGlyphs
        ForEach(entries, id: \.id) { entry in
            let id = entry.id
            let discloses = entry.row.holdsBeneath || entry.row.expands == true
            let open = discloses && session[open: .row(id)]
            let leading = CGFloat(entry.depth) * 16
            let connectsTimeline = section.style == .timeline && entries.last?.id != id
            let line = rowView(entry.row, leading: leading, connectsTimeline: connectsTimeline, columns: columns,
                               showsSymbol: !shared.contains(entry.row.id)).padding(.leading, leading)
            let probed = Group {
                if let listWidth { line.modifier(FaceListWidthProbe(list: listWidth)) }
                else { line }
            }
            if inList {
                listRow(probed, filled: filledInList).id(id)
            } else {
                probed.id(id)
            }
            if entry.row.expands == true, open {
                if inList { demanded(entry.row) }
                else { demanded(entry.row).layoutValue(key: FaceFlowLine.self, value: true) }
            }
        }
        let hidden = session.hiddenRows(section)
        if hidden > 0 {
            let line = foldLine("\(hidden) more", symbol: "chevron.down") { session[open: .more(section.id)] = true }
            if inList { listRow(line, filled: filledInList) } else { line }
        } else if expanded, section.rows.count > FacePageSession.foldAfter + 2 {
            let line = foldLine("Show fewer", symbol: "chevron.up") { session.collapseRows(section) }
            if inList { listRow(line, filled: filledInList) } else { line }
        }
    }

    private func foldLine(_ words: String, symbol: String, act: @escaping () -> Void) -> some View {
        let scope = (section.foldContext ?? section.title).flatMap { $0.isEmpty ? nil : $0 }
        return Button { withAnimation(Animation.respecting(.snappy, reduceMotion: reduceMotion)) { act() } } label: {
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

    private var flatRows: [(id: FaceItemID, row: PartFace.Row, depth: Int)] {
        session.visibleRows(section).map { (id: item($0.row), row: $0.row, depth: $0.depth) }
    }

    @ViewBuilder private func blockView(_ block: PartFace.Block) -> some View {
        if block.kind == "form" {
            FaceFormBlock(block: block, section: section.id, session: session, door: door)
        } else if block.kind == "chart", let chart = block.chart {
            FaceChartView(chart: chart)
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
            if let leaf { leaf(block) }
            else { Text(block.alt ?? block.view?.alt ?? PartFace.Block.updateNote).foregroundStyle(.secondary) }
        } else { FaceDocumentBlock(block: block, session: session, door: door) }
    }

    @ViewBuilder private func canvasView(_ block: PartFace.Block, _ canvas: PartFace.Canvas) -> some View {
        if canvas.asking, FaceView.door != "mac" {
            VStack(alignment: .leading, spacing: 4) {
                FaceCanvasView(canvas: canvas)
                Text("Runs on your Mac").font(style.detail).foregroundStyle(.secondary).padding(style.insets)
            }
        } else if canvas.asking {
            let item = FaceItemID(section: section.id, row: block.key, block: true)
            let failure = session[row: item.stateKey]?.refusal ?? session.operation(for: item.stateKey)?.outcome?.failure
            VStack(alignment: .leading, spacing: 4) {
                FaceCanvasView(canvas: canvas, ask: { call in
                    session.submit(item, row: block.key, action: PartFace.Ask.action, value: nil, call: call, door: door,
                                   expectedPageRevision: block.pageRevision)
                }, asking: session.held(item))
                if let failure { Text(failure.localizedDescription).font(style.detail).foregroundStyle(look ? style.inks.outcome(failure.effects) : style.inks.bad).padding(style.insets) }
            }
        } else {
            FaceCanvasView(canvas: canvas)
        }
    }

    @ViewBuilder private func demanded(_ row: PartFace.Row) -> some View {
        if let reading = session.collections.items[row.id] {
            if let face = reading.face {
                AnyView(FaceView(face: face, door: reading.door.scoped(to: reading.request.scope),
                                 session: session.children.page(section.id + "/" + row.id), leaf: leaf))
            } else {
                let status = Group {
                    if let failure = reading.failure { Text(failure).foregroundStyle(style.inks.bad).textSelection(.enabled) }
                    else if reading.cancelled { Text("Stopped waiting for " + row.title + ".").foregroundStyle(.secondary) }
                    else { FaceWaitingLine(words: "Waiting on " + row.title + "…", cancel: { session.collections.cancel(row.id) }) }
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
            let content = VStack(alignment: .leading, spacing: 6) {
                if let total = section.more?.total { Text("Showing \(section.rows.count) of \(total)").font(style.detail).foregroundStyle(.secondary) }
                if let failure = held?.failure { Text(failure).foregroundStyle(style.inks.bad).textSelection(.enabled) }
                if held?.cancelled == true { Text("Stopped waiting for this collection.").foregroundStyle(.secondary) }
                if held?.task != nil {
                    FaceWaitingLine(words: "Waiting on more rows…", cancel: { session.collections.cancel(collection.id) })
                } else if section.more != nil {
                    Button("Read more") { session.collections.more(collection, anchor: session.scrollAnchor?.row, door: door) }
                        .faceQuietButton()
                }
            }
            if inList { listRow(content, filled: filledInList) } else { content }
        }
    }

    private func rowView(_ row: PartFace.Row, leading: CGFloat, connectsTimeline: Bool, columns: [PartFace.Row], showsSymbol: Bool) -> some View {
        FaceRowView(row: row, item: FaceItemID(section: section.id, row: row.id), door: rowDoor(row),
                    session: session, focus: focus, move: move, sectionStyle: section.style ?? .list,
                    waiting: (section.style == .waiting && section.rows.first?.id == row.id) || row.running == true,
                    connectsTimeline: connectsTimeline, columns: columns, leading: leading, showsSymbol: showsSymbol)
            .environment(\.facePageKit, look)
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
        guard !inList, section.rows.count > 1, session.hiddenRows(section) == 0 else { return nil }
        let fits = section.rows.allSatisfy { row in
            row.control == nil && row.group.isEmpty && !row.holdsBeneath && row.expands != true && row.ask == nil
                && (row.actions ?? []).count <= 1 && (row.open != nil || (row.actions ?? []).count == 1)
                && (row.actions ?? []).allSatisfy { $0.role != .destructive }
        }
        return fits ? section.rows.map(tool) : nil
    }

    private func tool(_ row: PartFace.Row) -> FaceToolStrip.Tool {
        let item = self.item(row)
        let door = rowDoor(row)
        let operation = session.operation(for: item.stateKey)
        let outcome = operation?.checking == true ? nil : operation?.outcome
        var entries: [FaceToolStrip.Entry] = []
        if let link = row.open { entries.append(.init(id: "link:" + row.id, title: row.title, enabled: true) { door.open(link) }) }
        if let action = row.actions?.first {
            entries.append(.init(id: "act:" + row.id, title: row.open == nil ? row.title : row.title + " — " + action.label,
                                 enabled: action.unavailable == nil && !session.held(item)) {
                if let link = action.open { door.open(link) }
                else {
                    session.submit(item, row: row.id, action: action.id, value: nil, call: action.call, door: door,
                                   expectedPageRevision: row.pageRevision)
                }
            })
        }
        return .init(row: row, item: item, running: operation != nil && (operation?.outcome == nil || operation?.checking == true),
                     settled: session[row: item.stateKey]?.refusal != nil || outcome?.failure != nil || outcome?.unresolved == true
                         || outcome?.undo != nil || row.actions?.first?.unavailable != nil,
                     entries: entries)
    }

    private func pillView(_ row: PartFace.Row, leads: Bool) -> FaceRowView {
        FaceRowView(row: row, item: item(row), door: rowDoor(row), session: session, focus: focus, move: move, sectionStyle: .flow,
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

    private func rowDoor(_ row: PartFace.Row) -> any FaceDoor {
        if let collection, let scope = session.collections.scope(section: collection, row: row.id) { return door.scoped(to: scope) }
        return door
    }
}
