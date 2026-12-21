import CoreGraphics
import SwiftUI
import Foundation
// Blueprint: | `FaceRowView.swift` | Native row drawing, inline controls and local action settlement, owned here and drawn by small parts that take values (`FaceRowPlan`, what the row draws and where) and the row's acts (`FaceRowAct`), so each part's type is short and a part whose inputs did not change is skipped; a status whose actions show on hover holds only its own width at rest, so the title takes the room there is, and the actions take their room while shown; `look`, whether the row wears the house look (`FaceRowView+Kit`), is the page's `facePageKit` unless `FaceFence.keepsMain` keeps the row, and the row hands it on to its controls; `moves`, whether the look may also rearrange it (its actions in the status slot, one lead and the rest quiet, a destructive action in More), holds unless the row is asking the user to decide now (its tone is attention and `FaceFence.staysPut` holds it), and a row held so shows its whole detail and every action in main's order and emphasis on a line of its own, none in a menu, and tells its controls (`faceStaysPut`); its trailing control's width is measured in every look into the page's drawing and read only where a row lays its detail or hover actions by it, so a change of look reads the width already measured and a house row is never redrawn by it; a row built takes the focus a keyboard move holds for it in the session, and lets go of its pending confirmation only when it leaves or its control does |

struct FaceRowView: View {
    let row: PartFace.Row
    let item: FaceItemID
    let door: any FaceDoor
    let session: FacePageSession
    let focus: FocusState<FaceFocus?>.Binding
    let move: (FaceItemID, Int) -> Void
    let sectionStyle: PartFace.Style
    let waiting: Bool
    let connectsTimeline: Bool
    var columns: [PartFace.Row] = []
    var cellOf: String? = nil
    var leading: CGFloat = 0
    var showsSymbol = true
    var leadsStrip: Bool? = nil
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
    @State private var confirmationSource = UUID()
    @State private var hovering = false

    var body: some View {
        let plan = self.plan
        let act = self.act
        Group {
            if cellOf != nil { FaceRowCell(plan: plan, act: act) }
            else { FaceRowItem(plan: plan, act: act, hovering: $hovering) }
        }
        #if !os(macOS)
        .modifier(FaceConfirmationDialog(pending: $pendingConfirmation))
        #endif
        .onAppear {
            if session.mount(item) { focus.wrappedValue = .row(item) }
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
        .layoutValue(key: FaceFlowLine.self, value: cellOf == nil && sectionStyle == .flow && !inList && !pill)
        .environment(\.facePageKit, look)
        .environment(\.faceStaysPut, holdsPlace)
    }

    private var plan: FaceRowPlan {
        FaceRowPlan(row: row, sectionStyle: sectionStyle, columns: columns, leading: leading, leadsStrip: leadsStrip, waiting: waiting,
                    connectsTimeline: connectsTimeline, inList: inList, look: look, moves: moves, glyph: glyph,
                    measuresControl: measuresControl, width: width, compact: compact, hovering: hovering, focused: focused,
                    discloses: discloses, disclosed: disclosed, rowInsets: rowInsets, speaks: speaks, clampsValueLabel: clampsValueLabel,
                    keepsActions: keepsActions, pill: pill, slotsActions: slotsActions, holdsActions: holdsActions,
                    actionsBeside: actionsBeside, actionsOnHover: actionsOnHover, stripBeneath: stripBeneath, whole: whole,
                    stacksDetail: stacksDetail, detailFitsBeside: detailFitsBeside, trailingWidth: trailingWidth,
                    titleLeading: titleLeading, selectsInlineText: selectsInlineText, pending: pendingOperation != nil,
                    cancelling: pendingOperation?.cancelling == true, label: label, answers: answers)
    }

    private var act: FaceRowAct {
        #if os(macOS)
        return FaceRowAct(row: row, item: item, door: door, session: session, focus: focus, move: move, actions: actions,
                          primary: primary, source: confirmationSource, text: text, confirmations: confirmations)
        #else
        return FaceRowAct(row: row, item: item, door: door, session: session, focus: focus, move: move, actions: actions,
                          primary: primary, source: confirmationSource, text: text, confirmation: $pendingConfirmation)
        #endif
    }

    private var selectsInlineText: Bool {
        #if os(macOS)
        inlineTextSelection && sectionStyle == .note && actions.isEmpty && row.open == nil && !discloses
            && row.control == nil && row.group.isEmpty && row.meter == nil
        #else
        false
        #endif
    }
    private var inList: Bool { listWidth != nil }
    private var look: Bool {
        #if os(macOS)
        pageKit && !FaceFence.keepsMain(row)
        #else
        false
        #endif
    }
    private var holdsPlace: Bool { look && row.tone == .attention && FaceFence.staysPut(row) }
    private var moves: Bool { look && !holdsPlace }
    private var glyph: String? { look && !showsSymbol ? nil : row.symbol.flatMap { $0.isEmpty ? nil : $0 } }
    private var measuresControl: Bool { FaceDrawing.measures(row) }
    private var readsControlWidth: Bool { measuresControl && (!look || !row.group.isEmpty) }
    private var trailingWidth: CGFloat { readsControlWidth ? session[controlWidth: item.stateKey] : 0 }
    private var width: CGFloat { max(0, (listWidth?.width ?? containerWidth) - leading) }

    private var actions: [PartFace.Action] { (row.actions ?? []) + (row.ask.map { [$0.button(on: FaceView.door)] } ?? []) }
    private var operation: FacePageSession.Operation? { session.operation(for: item.stateKey) }
    private var pendingOperation: FacePageSession.Operation? { operation?.outcome == nil || operation?.checking == true ? operation : nil }
    private var sent: String? { operation?.outcome == nil ? operation?.submission.value : nil }
    private var compact: Bool {
        let insets = style.insets.leading + style.insets.trailing
        if inList, leading == 0, let listCompact, listCompact.insets == insets { return listCompact.value }
        let given = inList ? width + insets : width
        return given > 0 && given < 420
    }
    private var focused: Bool { focus.wrappedValue?.item == item }
    private var discloses: Bool { cellOf == nil && (row.holdsBeneath || row.expands == true) }
    private var disclosed: Bool { discloses && session[open: .row(item)] }
    private var rowInsets: EdgeInsets {
        if inList { return EdgeInsets() }
        if sectionStyle == .note || sectionStyle == .timeline || sectionStyle == .flow {
            let edge = look && sectionStyle != .flow ? style.headingInset : 0
            return EdgeInsets(top: style.insets.top, leading: edge, bottom: style.insets.bottom, trailing: 0)
        }
        return style.insets
    }
    private var hasTrailingContent: Bool {
        row.control != nil || row.meter != nil || row.value?.isEmpty == false || row.at != nil || !row.group.isEmpty
    }
    private var speaks: Bool {
        !row.title.isEmpty || row.detail?.isEmpty == false || glyph != nil || hasTrailingContent || row.open != nil
            || discloses || waiting || sectionStyle == .timeline
    }
    private var clampsValueLabel: Bool { sectionStyle == .values && hasTrailingContent }
    private var primary: PartFace.Action? {
        let primaries = actions.filter { $0.role == .primary }
        return primaries.count == 1 ? primaries.first : actions.count == 1 ? actions.first : nil
    }
    private var keepsActions: Bool {
        sectionStyle == .flow || row.tone == .attention || actions.contains { $0.role == .primary }
            || (row.open == nil && row.control == nil && actions.count == 1 && (row.value ?? "").isEmpty) || (slotsActions && whole)
    }
    private var pill: Bool {
        sectionStyle == .flow && !inList && !discloses && row.control == nil && row.group.isEmpty && (row.open != nil || actions.count <= 1)
    }
    private var slotsActions: Bool {
        moves && cellOf == nil && row.group.isEmpty && !actions.isEmpty && speaks && !pill && sectionStyle != .flow
    }
    private var holdsActions: Bool {
        holdsPlace && cellOf == nil && row.group.isEmpty && !actions.isEmpty && speaks && !pill && sectionStyle != .flow
    }
    private var actionsBeside: Bool { slotsActions && !whole && !compact && !hasTrailingContent }
    private var actionsOnHover: Bool { slotsActions && !keepsActions && !compact && hasTrailingContent && row.control == nil }
    private var stripBeneath: Bool { slotsActions ? !actionsBeside && !actionsOnHover : keepsActions || holdsActions }
    private var whole: Bool { row.tone == .attention || (look && row.tone == .failed) }
    private var stacksDetail: Bool {
        compact || waiting || sectionStyle == .waiting || row.tone == .attention || row.tone == .failed || slotsActions
    }
    private var detailFitsBeside: Bool {
        let room = width - rowInsets.leading - rowInsets.trailing - trailingWidth - 24
        return room - CGFloat(row.title.count) * 7.5 > 120
    }
    private var titleLeading: CGFloat {
        (discloses ? FaceRowPlan.chevron + 8 : 0) + (waiting ? FaceRowPlan.spinner : 0) + (sectionStyle == .timeline ? 15 : 0)
            + (glyph != nil ? 26 : 0)
    }
    private var answers: [PartFace.Action] {
        let shown = actions.contains { $0.aside != true } ? actions.filter { $0.aside != true } : actions
        let calm = shown.filter { $0.role != .destructive }
        let drawn = moves && !calm.isEmpty ? calm : shown
        guard let lead = primary, drawn.contains(where: { $0.id == lead.id }) else { return drawn }
        return [lead] + drawn.filter { $0.id != lead.id }
    }

    private var text: String {
        [row.title, row.detail, row.value, controlWords, groupWords, row.at].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
    }
    private var label: String { cellOf.map { $0 + ", " + row.title } ?? row.title }
    private var groupWords: String? {
        guard !row.group.isEmpty else { return nil }
        return row.group.map { child in
            let operation = session.operation(for: FaceItemID(section: item.section, row: child.id).stateKey)
            let sent = operation?.outcome == nil ? operation?.submission.value : nil
            guard let on = child.control?.on else { return child.title }
            return child.title + ((sent.map { $0 == "on" } ?? on) ? " on" : " off")
        }.joined(separator: ", ")
    }
    private var controlWords: String? {
        guard let control = row.control else { return nil }
        if let text = control.text { return session.drafts.value(session.draftKey(item), seed: text) }
        if let number = control.number { return FaceRowAct.numberValue(number, operation: operation).map(PartFace.amount) }
        if let date = control.date { return sent ?? date }
        if let on = control.on { return (sent.map { $0 == "on" } ?? on) ? "on" : "off" }
        let selected = sent ?? control.selected
        return control.options?.first { $0.id == selected }?.label
    }
}
