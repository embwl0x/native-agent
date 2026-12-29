import CoreGraphics
import SwiftUI
import Foundation
// Blueprint: | `FaceRowView.swift` | Native row drawing, inline controls and local action settlement, owned here and drawn by small parts that take values (`FaceRowPlan`, what the row draws and where) and the row's acts (`FaceRowAct`), so each part's type is short and a part whose inputs did not change is skipped, as is the whole row when its own values did not (`==`: its focus and folds are read from the session, each observed by itself); a status whose actions show on hover holds only its own width at rest, so the title takes the room there is, and the actions take their room while shown; `look`, whether the row wears the house look (`FaceRowView+Kit`), is the page's `facePageKit` unless `FaceFence.keepsMain` keeps the row, and the row hands it on to its controls; `moves`, whether the look may also rearrange it (its actions in the status slot, one lead and the rest quiet, a destructive action in More), holds unless the row is asking the user to decide now (its tone is attention and `FaceFence.staysPut` holds it), and a row held so shows its whole detail and every action in main's order and emphasis on a line of its own, none in a menu, and tells its controls (`faceStaysPut`); its trailing control's width is measured in every look into the page's drawing and read only where a row lays its detail or hover actions by it, so a change of look reads the width already measured and a house row is never redrawn by it; a row built takes the focus a keyboard move holds for it in the session, and lets go of its pending confirmation only when it leaves or its control does |

struct FaceRowView: View, Equatable {
    let row: PartFace.Row
    let item: FaceItemID
    let host: FaceHost
    let scope: String?
    let session: FacePageSession
    let focus: FocusState<FaceFocus?>.Binding
    let sectionStyle: PartFace.Style
    let waiting: Bool
    let connectsTimeline: Bool
    var columns: [PartFace.Row] = []
    var cellOf: String? = nil
    var leading: CGFloat = 0
    var showsSymbol = true
    var unfolds = false
    var leadsStrip: Bool? = nil
    var found = false
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.faceContainerWidth) private var containerWidth
    #if os(macOS)
    @Environment(FaceConfirmations.self) private var confirmations
    @Environment(\.faceInlineTextSelection) private var inlineTextSelection
    #else
    @State private var pendingConfirmation: FaceConfirmations.Request?
    #endif
    @Environment(\.faceStyle) private var style
    @Environment(\.faceListWidth) private var listWidth
    @Environment(\.faceListCompact) private var listCompact
    @Environment(\.facePageKit) private var pageKit
    @Environment(\.facePage) private var page
    @Environment(\.pieceExposure) private var pieceExposure
    @Environment(\.readingNews) private var readingNews
    @State private var confirmationSource = UUID()
    @State private var hovering = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.item == rhs.item && lhs.host === rhs.host && lhs.scope == rhs.scope && lhs.session === rhs.session
            && lhs.sectionStyle == rhs.sectionStyle && lhs.waiting == rhs.waiting && lhs.connectsTimeline == rhs.connectsTimeline
            && lhs.columns == rhs.columns && lhs.cellOf == rhs.cellOf && lhs.leading == rhs.leading
            && lhs.showsSymbol == rhs.showsSymbol && lhs.unfolds == rhs.unfolds && lhs.leadsStrip == rhs.leadsStrip && lhs.found == rhs.found
    }

    var body: some View {
        let act = self.act
        let plan = self.plan(act)
        Group {
            if cellOf != nil { FaceRowCell(plan: plan, act: act) }
            else { FaceRowItem(plan: plan, act: act, hovering: $hovering) }
        }
        #if !os(macOS)
        .modifier(FaceConfirmationDialog(pending: $pendingConfirmation))
        #endif
        .onAppear {
            if let awaited = session.mount(item) { focus.wrappedValue = awaited }
        }
        .onDisappear {
            hovering = false
            act.dismiss(.row(confirmationSource))
            act.dismiss(.control(confirmationSource))
            session.unmount(item)
        }
        .onChange(of: row.control == nil) { _, gone in
            if gone { act.dismiss(.control(confirmationSource)) }
        }
        .reportingPiece(row, includingNews: readingNews, to: pieceExposure)
        .layoutValue(key: FaceFlowLine.self, value: cellOf == nil && sectionStyle == .flow && !plan.inList && !plan.pill)
        .environment(\.facePageKit, plan.look)
        .environment(\.faceStaysPut, plan.look && !plan.moves)
    }

    private func plan(_ act: FaceRowAct) -> FaceRowPlan {
        let actions = act.actions
        #if os(macOS)
        let look = pageKit && !FaceFence.keepsMain(row)
        let selectsInlineText = inlineTextSelection && sectionStyle == .note && actions.isEmpty && row.open == nil && !discloses
            && row.control == nil && row.group.isEmpty && row.meter == nil && row.named == nil && row.about == nil
        #else
        let look = false, selectsInlineText = false
        #endif
        let holdsPlace = look && row.tone == .attention && FaceFence.staysPut(row)
        let moves = look && !holdsPlace
        let glyph: String? = look && !showsSymbol ? nil : row.symbol.flatMap { $0.isEmpty ? nil : $0 }
        let measuresControl = FaceDrawing.measures(row)
        let trailingWidth: CGFloat = measuresControl && (!look || !row.group.isEmpty) ? session[controlWidth: item.stateKey] : 0
        let rowInsets = insets(look: look)
        let room = width - rowInsets.leading - rowInsets.trailing - trailingWidth - 24
        let detailFitsBeside = room - CGFloat(row.title.count) * 7.5 > 120
        let titleLeading: CGFloat = (discloses || leavesArrow ? FaceRowPlan.chevron + 8 : 0) + (waiting ? FaceRowPlan.spinner : 0)
            + (sectionStyle == .timeline ? 15 : 0) + (glyph != nil ? FaceRowPlan.glyph : 0)
        let trailing = row.control != nil || row.meter != nil || row.value?.isEmpty == false || row.at != nil || !row.group.isEmpty
        let speaks = !row.title.isEmpty || row.detail?.isEmpty == false || glyph != nil || trailing || row.open != nil
            || discloses || waiting || sectionStyle == .timeline
        let whole = row.tone == .attention || (look && row.tone == .failed)
        let pill = sectionStyle == .flow && !inList && !discloses && row.control == nil && row.group.isEmpty && FaceFence.capsule(row, actions)
        let strip = cellOf == nil && row.group.isEmpty && !actions.isEmpty && speaks && sectionStyle != .flow
        let slotsActions = moves && strip, holdsActions = holdsPlace && strip
        let keepsActions = sectionStyle == .flow || row.tone == .attention || actions.contains { $0.role == .primary }
            || (row.open == nil && row.control == nil && actions.count == 1 && (row.value ?? "").isEmpty) || (slotsActions && whole)
        let compact = self.compact
        let actionsBeside = slotsActions && !whole && !compact && !trailing
        let actionsOnHover = slotsActions && !keepsActions && !compact && trailing && row.control == nil
        let stripBeneath = slotsActions ? !actionsBeside && !actionsOnHover : keepsActions || holdsActions
        let stacksDetail = compact || waiting || sectionStyle == .waiting || row.tone == .attention || row.tone == .failed || slotsActions
        let operation = session.operation(for: item.stateKey)
        let pendingOperation = operation?.outcome == nil || operation?.checking == true ? operation : nil
        return FaceRowPlan(row: row, sectionStyle: sectionStyle, columns: columns, leading: leading, leadsStrip: leadsStrip, waiting: waiting,
                    connectsTimeline: connectsTimeline, inList: inList, look: look, moves: moves, glyph: glyph,
                    measuresControl: measuresControl, width: width, compact: compact, hovering: hovering, focused: focused,
                    discloses: discloses, disclosed: disclosed, leavesArrow: leavesArrow, rowInsets: rowInsets, speaks: speaks, clampsValueLabel: sectionStyle == .values && trailing,
                    keepsActions: keepsActions, pill: pill, slotsActions: slotsActions, holdsActions: holdsActions,
                    actionsBeside: actionsBeside, actionsOnHover: actionsOnHover, stripBeneath: stripBeneath, whole: whole,
                    stacksDetail: stacksDetail, detailBeneath: look || page && !whole,
                    detailFolds: look ? moves : !FaceFence.staysPut(row), detailFitsBeside: detailFitsBeside, trailingWidth: trailingWidth,
                    titleLeading: titleLeading, selectsInlineText: selectsInlineText, pending: pendingOperation != nil,
                    landed: session.landed(item) && session.asking(item, row) == nil,
                    cancelling: pendingOperation?.cancelling == true, label: label, answers: answers(act, moves: moves))
    }

    private var act: FaceRowAct {
        var actions = row.actions ?? []
        if let ask = row.ask { actions.append(ask.button(on: FaceView.door)) }
        let primaries = actions.filter { $0.role == .primary }
        let primary = primaries.count == 1 ? primaries.first : actions.count == 1 ? actions.first : nil
        #if os(macOS)
        return FaceRowAct(row: row, item: item, host: host, scope: scope, session: session, focus: focus, actions: actions,
                          primary: primary, source: confirmationSource, text: text, pieceExposure: pieceExposure, confirmations: confirmations)
        #else
        return FaceRowAct(row: row, item: item, host: host, scope: scope, session: session, focus: focus, actions: actions,
                          primary: primary, source: confirmationSource, text: text, pieceExposure: pieceExposure, confirmation: $pendingConfirmation)
        #endif
    }

    private var inList: Bool { listWidth != nil }
    private var width: CGFloat { max(0, (listWidth?.width ?? containerWidth) - leading) }

    private var compact: Bool {
        if textSize.isAccessibilitySize { return true }
        let insets = style.insets.leading + style.insets.trailing
        if inList, leading == 0, let listCompact, listCompact.insets == insets { return listCompact.value }
        let given = inList ? width + insets : width
        return given > 0 && given < 420
    }
    private var focused: Bool { session[focused: item] }
    private var discloses: Bool { cellOf == nil && row.unfolds }
    private var leavesArrow: Bool { cellOf == nil && unfolds && !discloses }
    private var disclosed: Bool { discloses && (found || session[open: .row(item)]) }
    private func insets(look: Bool) -> EdgeInsets {
        if inList { return EdgeInsets() }
        if sectionStyle == .note || sectionStyle == .timeline || sectionStyle == .flow {
            let edge = look && sectionStyle != .flow ? style.headingInset : 0
            return EdgeInsets(top: style.insets.top, leading: edge, bottom: style.insets.bottom, trailing: 0)
        }
        return style.insets
    }
    private func answers(_ act: FaceRowAct, moves: Bool) -> [PartFace.Action] {
        let actions = act.actions
        let main = actions.filter { $0.aside != true }
        let shown = main.isEmpty ? actions : main
        let calm = moves ? shown.filter { $0.role != .destructive } : []
        let drawn = calm.isEmpty ? shown : calm
        guard let lead = act.primary, drawn.contains(where: { $0.id == lead.id }) else { return drawn }
        return [lead] + drawn.filter { $0.id != lead.id }
    }

    private var text: String {
        [row.title, row.detail, row.value, controlWords, groupWords, row.at].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
    }
    private var label: String { cellOf.map { $0 + ", " + row.title } ?? row.title }
    private var groupWords: String? {
        guard !row.group.isEmpty else { return nil }
        return row.group.map { child in
            let item = FaceItemID(section: item.section, row: child.id)
            guard let control = child.control, control.on != nil else { return child.title }
            return [child.title + " " + (session.drawn(item, control) ?? ""), session.asking(item, child)].compactMap { $0 }.joined(separator: " — ")
        }.joined(separator: ", ")
    }
    private var controlWords: String? {
        guard let control = row.control else { return nil }
        if let text = control.text {
            let written = session.drafts.value(session.draftKey(item), seed: text)
            return session.unsaved(item, row).map { written + ". " + $0 } ?? written
        }
        return [session.drawn(item, control).map(control.words), session.asking(item, row)].compactMap { $0 }.joined(separator: " — ")
    }
}
