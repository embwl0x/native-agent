import CoreGraphics
import SwiftUI
import Foundation
#if os(iOS)
import UIKit
#endif
// Blueprint: | `FaceRowView.swift` | Native row drawing, inline controls and local action settlement |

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
    @Environment(\.faceContainerWidth) private var containerWidth
    #if os(macOS)
    @Environment(FaceConfirmations.self) private var confirmations
    @Environment(\.faceInlineTextSelection) private var inlineTextSelection
    private var selectsInlineText: Bool {
        inlineTextSelection && sectionStyle == .note && actions.isEmpty && row.open == nil && !discloses
            && row.control == nil && row.group.isEmpty && row.meter == nil
    }
    private var pendingConfirmation: FaceConfirmations.Request? {
        get { confirmations.pending }
        nonmutating set { confirmations.pending = newValue }
    }
    #else
    @State private var pendingConfirmation: FaceConfirmations.Request?
    #endif
    @Environment(\.faceStyle) private var style
    @Environment(\.faceListWidth) private var listWidth
    @Environment(\.faceListCompact) private var listCompact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var inList: Bool { listWidth != nil }
    @State private var confirmationSource = UUID()
    @State private var hovering = false
    @State private var trailingWidth: CGFloat = 0
    private var measuresControl: Bool { row.control != nil || row.group.contains { $0.control != nil } }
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
    private var handlesRowKeys: Bool { focused && focus.wrappedValue != .control(item) }
    private var discloses: Bool { cellOf == nil && (row.holdsBeneath || row.expands == true) }
    private var disclosed: Bool { discloses && session[open: .row(item)] }
    private var rowInsets: EdgeInsets {
        if inList { return EdgeInsets() }
        if sectionStyle == .note || sectionStyle == .timeline || sectionStyle == .flow {
            return EdgeInsets(top: style.insets.top, leading: 0, bottom: style.insets.bottom, trailing: 0)
        }
        return style.insets
    }
    private var hasTrailingContent: Bool {
        row.control != nil || row.meter != nil || row.value?.isEmpty == false || row.at != nil || !row.group.isEmpty
    }
    private var speaks: Bool {
        !row.title.isEmpty || row.detail?.isEmpty == false || row.symbol?.isEmpty == false || hasTrailingContent || row.open != nil
            || discloses || waiting || sectionStyle == .timeline
    }
    private var clampsValueLabel: Bool { sectionStyle == .values && hasTrailingContent }
    private var primary: PartFace.Action? {
        let primaries = actions.filter { $0.role == .primary }
        return primaries.count == 1 ? primaries.first : actions.count == 1 ? actions.first : nil
    }
    private var keepsActions: Bool {
        sectionStyle == .flow || row.tone == .attention || actions.contains { $0.role == .primary }
            || (row.open == nil && row.control == nil && actions.count == 1 && (row.value ?? "").isEmpty)
    }
    private var pill: Bool {
        sectionStyle == .flow && !inList && !discloses && row.control == nil && row.group.isEmpty && (row.open != nil || actions.count <= 1)
    }
    private var text: String {
        [row.title, row.detail, row.value, controlWords, groupWords, row.at].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
    }
    private var label: String { cellOf.map { $0 + ", " + row.title } ?? row.title }
    private var groupWords: String? {
        guard !row.group.isEmpty else { return nil }
        return row.group.map { child in
            let operation = session.operation(for: childItem(child).stateKey)
            let sent = operation?.outcome == nil ? operation?.submission.value : nil
            guard let on = child.control?.on else { return child.title }
            return child.title + ((sent.map { $0 == "on" } ?? on) ? " on" : " off")
        }.joined(separator: ", ")
    }
    private func childItem(_ child: PartFace.Row) -> FaceItemID { FaceItemID(section: item.section, row: child.id) }
    private var controlWords: String? {
        guard let control = row.control else { return nil }
        if let text = control.text { return session.drafts.value(key, seed: text) }
        if let number = control.number { return numberValue(number).map(PartFace.amount) }
        if let date = control.date { return sent ?? date }
        if let on = control.on { return (sent.map { $0 == "on" } ?? on) ? "on" : "off" }
        let selected = sent ?? control.selected
        return control.options?.first { $0.id == selected }?.label
    }
    private func numberValue(_ number: PartFace.Control.Number) -> Double? {
        guard let operation, operation.outcome == nil, operation.submission.action == "set" else { return number.value }
        guard case .double(let value)? = operation.submission.expectedCall.args["value"] else { return nil }
        return value
    }
    private var key: String { session.draftKey(item) }

    var body: some View {
        Group {
            if cellOf != nil { cell }
            else { line }
        }
        #if !os(macOS)
        .modifier(FaceConfirmationDialog(pending: $pendingConfirmation))
        #endif
        .onDisappear {
            hovering = false
            dismissConfirmation(.row(confirmationSource))
        }
        .layoutValue(key: FaceFlowLine.self, value: cellOf == nil && sectionStyle == .flow && !inList && !pill)
    }

    private var line: some View {
        Group {
            #if os(macOS)
            if selectsInlineText { lineContent }
            else { lineContent.contextMenu { menu } }
            #else
            lineContent.contextMenu { menu }
            #endif
        }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(text))
            .accessibilityActions { accessibleActions }
            #if os(macOS)
            .focusable().focused(focus, equals: .row(item))
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard handlesRowKeys else { return .ignored }
                move(item, press.key == .downArrow ? 1 : -1)
                return .handled
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                guard handlesRowKeys, discloses else { return .ignored }
                let expand = press.key == .rightArrow
                guard disclosed != expand else { return .ignored }
                withAnimation(Animation.respecting(.snappy, reduceMotion: reduceMotion)) {
                    session[open: .row(item)] = expand
                }
                return .handled
            }
            .onKeyPress(.return) {
                if case .action(let focusedItem, let id)? = focus.wrappedValue, focusedItem == item,
                   let action = actions.first(where: { $0.id == id }) {
                    perform(action); return .handled
                }
                guard focus.wrappedValue == .row(item) else { return .ignored }
                return activate() ? .handled : .ignored
            }
            .onKeyPress(.space) {
                guard focus.wrappedValue == .row(item), let control = row.control, let on = control.on else { return .ignored }
                set((sent.map { $0 == "on" } ?? on) ? "off" : "on", control)
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "c")) { press in
                guard press.modifiers == .command, handlesRowKeys else { return .ignored }
                copy(); return .handled
            }
            #else
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                ForEach(actions) { action in
                    Button(action.label) { perform(action) }
                        .foregroundStyle(.primary)
                        .buttonStyle(.automatic)
                        .disabled(session.held(item) || action.unavailable != nil)
                }
            }
            #endif
    }

    private var lineContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            surface
            outcomeView
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var surface: some View {
        if pill {
            HStack(spacing: 8) {
                Button { _ = activate() } label: {
                    Text(row.title).font(.callout).lineLimit(1)
                        .foregroundStyle(row.tone == .failed ? FaceTone.color(.failed) : .primary)
                        .opacity(pendingOperation == nil ? 1 : 0)
                        .overlay { if pendingOperation != nil { ProgressView().controlSize(.mini) } }
                        .padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(.foreground.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .disabled(row.open == nil && (primary == nil || primary?.unavailable != nil || session.held(item)))
                .accessibilityHint(Text(row.detail ?? ""))
                #if os(macOS)
                .help(row.detail ?? "")
                #endif
                if let pendingOperation { cancelButton(pendingOperation).font(style.detail) }
            }
        } else {
            rowBody
                .frame(maxWidth: .infinity, minHeight: max(0, style.minimumHeight - style.insets.top - style.insets.bottom), alignment: .leading)
                .padding(rowInsets)
                .background {
                    (hovering || focused ? style.elevation : Color.clear)
                        .animation(Animation.respecting(.easeOut(duration: 0.12), reduceMotion: reduceMotion), value: hovering || focused)
                }
                .overlay(alignment: compact && measuresControl ? .topTrailing : .trailing) {
                    #if os(macOS)
                    if row.group.isEmpty {
                        let inset = !compact && measuresControl && pendingOperation == nil ? trailingWidth + 12 : 0
                        floatingActions
                            .padding(.leading, rowInsets.leading)
                            .padding(.trailing, rowInsets.trailing + inset)
                            .padding(.top, compact && measuresControl && pendingOperation == nil ? rowInsets.top : 0)
                    }
                    #endif
                }
        }
    }

    #if os(macOS)
    @ViewBuilder private var floatingActions: some View {
        if let pendingOperation {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                cancelButton(pendingOperation)
            }
            .font(style.detail).padding(4).background(style.actionSurface, in: RoundedRectangle(cornerRadius: 6))
        } else if !keepsActions, !actions.isEmpty, hovering || focused,
                  !row.group.isEmpty || !measuresControl || trailingWidth > 0 {
            actionStrip.padding(4).background(style.actionSurface, in: RoundedRectangle(cornerRadius: 6))
        }
    }
    #endif

    private func cancelButton(_ operation: FacePageSession.Operation) -> some View {
        Button(door.cancellationLabel) { session.cancel(item) }.disabled(operation.cancelling).buttonStyle(.plain)
    }

    @ViewBuilder private var rowBody: some View {
        #if os(macOS)
        if selectsInlineText {
            SelectableFaceRowText(row: row, copyText: text, session: session)
        } else { rowFields }
        #else
        rowFields
        #endif
    }

    private var rowFields: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !row.group.isEmpty {
                FaceBesideOrBeneath(spacing: 12, lineSpacing: 4) {
                    titleAndDetail
                        #if os(macOS)
                        .frame(minHeight: (!keepsActions && !actions.isEmpty) || pendingOperation != nil ? 32 : 0, alignment: .leading)
                        .overlay(alignment: .trailing) { floatingActions }
                        #endif
                    trailing
                }
            } else if speaks, compact {
                titleAndDetail
                trailing.frame(maxWidth: .infinity, alignment: .leading)
            } else if speaks {
                HStack(alignment: stacksDetail ? .top : .center, spacing: 12) {
                    titleAndDetail
                        .frame(width: clampsValueLabel ? max(0, width * 0.45) : nil, alignment: .leading)
                        .frame(maxWidth: clampsValueLabel ? nil : .infinity, alignment: .leading)
                    trailing
                        .frame(maxWidth: row.control?.text != nil || clampsValueLabel ? .infinity : nil, alignment: .trailing)
                }
            }
            if keepsActions { actionStrip.padding(.leading, titleLeading) }
        }
        .background(alignment: .topLeading) {
            if connectsTimeline && !inList {
                Rectangle().fill(.foreground.opacity(0.14))
                    .frame(width: 1)
                    .padding(.top, 13)
                    .padding(.bottom, -(rowInsets.top + rowInsets.bottom + 6))
                    .offset(x: 3 - leading)
            }
        }
    }

    private var chevronSize: CGFloat {
        #if os(iOS)
        28
        #else
        24
        #endif
    }

    private var titleLeading: CGFloat {
        #if os(iOS)
        let spinner: CGFloat = 28
        #else
        let spinner: CGFloat = 24
        #endif
        return (discloses ? chevronSize + 8 : 0) + (waiting ? spinner : 0) + (sectionStyle == .timeline ? 15 : 0)
            + (row.symbol?.isEmpty == false ? 26 : 0)
    }

    private var titleAndDetail: some View {
        HStack(alignment: .top, spacing: 8) {
            if sectionStyle == .timeline {
                Circle().fill(FaceTone.color(row.tone)).frame(width: 7, height: 7).padding(.top, 6).offset(x: -leading)
                    .accessibilityHidden(true)
            }
            if discloses {
                Button {
                    withAnimation(Animation.respecting(.snappy, reduceMotion: reduceMotion)) {
                        session[open: .row(item)].toggle()
                    }
                } label: {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(disclosed ? 90 : 0))
                        .frame(width: chevronSize, height: chevronSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text((disclosed ? "Collapse " : "Expand ") + row.title))
                .accessibilityValue(disclosed ? "Expanded" : "Collapsed")
            }
            if waiting { ProgressView().controlSize(.small) }
            if let symbol = row.symbol, !symbol.isEmpty {
                Image(systemName: symbol).foregroundStyle(FaceTone.color(row.tone)).frame(width: 18)
                    .accessibilityHidden(true)
            }
            Group {
                if stacksDetail {
                    VStack(alignment: .leading, spacing: 2) { titleWords; detailWords }
                } else {
                    besideTitle
                    #if os(macOS)
                    .help(row.detail ?? "")
                    #endif
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            focus.wrappedValue = .row(item)
            if let link = row.open { door.open(link) }
        }
    }

    private var whole: Bool { row.tone == .attention }

    private var titleWords: some View {
        FaceWordTitle(title: row.title, whole: whole).font(style.title)
            .foregroundStyle(row.tone == .failed ? AnyShapeStyle(FaceTone.color(.failed))
                : row.tone == .quiet || sectionStyle == .note ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
    }

    @ViewBuilder private var detailWords: some View {
        if let detail = row.detail, !detail.isEmpty {
            if whole {
                Text(detail).font(style.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                let singleLine = detail.split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if !singleLine.isEmpty {
                    Text(singleLine).font(style.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
        }
    }

    private var stacksDetail: Bool {
        compact || waiting || sectionStyle == .waiting || row.tone == .attention || row.tone == .failed
    }

    private var detailFitsBeside: Bool {
        let room = width - rowInsets.leading - rowInsets.trailing - trailingWidth - 24
        return room - CGFloat(row.title.count) * 7.5 > 120
    }

    @ViewBuilder private var besideTitle: some View {
        if measuresControl {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                titleWords.layoutPriority(1)
                if detailFitsBeside { detailWords }
            }
        } else if row.detail?.isEmpty == false {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    titleWords.layoutPriority(1)
                    detailWords
                }
                .frame(idealWidth: CGFloat(row.title.count) * 7.5 + 132)
                titleWords
            }
        } else { titleWords }
    }

    @ViewBuilder private var trailing: some View {
        if measuresControl {
            trailingContent.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trailingWidth = $0 }
        } else { trailingContent }
    }

    private var trailingContent: some View {
        VStack(alignment: compact ? .leading : .trailing, spacing: 2) {
            if !row.group.isEmpty { group }
            if let control = row.control { controlView(control) }
            if row.meter != nil || row.value?.isEmpty == false {
                HStack(spacing: 8) {
                    if let meter = row.meter { FaceMeterBar(meter: meter, color: row.tone.map(FaceTone.color) ?? .secondary) }
                    if let value = row.value, !value.isEmpty {
                        Text(value).font(style.value).foregroundStyle(row.tone.map(FaceTone.color) ?? .secondary).lineLimit(1)
                    }
                }
            }
            if let at = row.at {
                Text(FaceTime.short(at) ?? at).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            } else if row.open != nil && row.control == nil && row.value == nil {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }

    private var group: some View {
        FaceGroupCells(spacing: style.insets.trailing, lineSpacing: 4) {
            ForEach(columns.isEmpty ? row.group : columns) { column in
                let child = row.group.first(where: { $0.title == column.title })
                Group {
                    if let child {
                        groupCell(child).id(child.id)
                    } else {
                        groupCell(column, item: FaceItemID(section: item.section, row: "unseen:" + row.id + "/" + column.id))
                            .disabled(true).hidden().accessibilityHidden(true).id("unseen:" + column.id)
                    }
                }
                .layoutValue(key: FaceUnseenCell.self, value: child == nil)
            }
        }
    }

    private func groupCell(_ child: PartFace.Row, item: FaceItemID? = nil) -> FaceRowView {
        FaceRowView(row: child, item: item ?? childItem(child), door: door, session: session, focus: focus, move: move, sectionStyle: sectionStyle,
                    waiting: false, connectsTimeline: false, cellOf: row.title)
    }

    private var cell: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(row.title).font(style.detail).foregroundStyle(.secondary).lineLimit(1).fixedSize().accessibilityHidden(true)
            if let control = row.control {
                controlView(control).controlSize(.small)
                    .opacity(pendingOperation == nil ? 1 : 0)
                    .overlay { if pendingOperation != nil { ProgressView().controlSize(.mini) } }
            }
        }
        #if os(macOS)
        .help(row.detail ?? "")
        #endif
    }

    private func controlView(_ control: PartFace.Control) -> some View {
        controlBody(control).onDisappear { dismissConfirmation(.control(confirmationSource)) }
    }

    @ViewBuilder private func controlBody(_ control: PartFace.Control) -> some View {
        if let text = control.text {
            FaceFieldInput.line(label, placeholder: control.placeholder ?? "", text: Binding(
                get: { session.drafts.value(key, seed: text) }, set: { session.drafts.set($0, for: key, baseline: text) }))
                .frame(maxWidth: .infinity).focused(focus, equals: .control(item))
                .onSubmit {
                    let value = session.drafts.value(key, seed: text)
                    submit("set", value, control.settingCall(value))
                }
        } else if let number = control.number {
            if let value = numberValue(number), let scale = number.sliderScale {
                FaceSlider(label: label, value: value, scale: scale, settle: { set(String($0), control) }, live: live(control))
                .onChange(of: row.pageRevision) { _, now in session.revised(item, row: row.id, to: now) }
                .focused(focus, equals: .control(item)).disabled(session.held(item))
            } else if let value = numberValue(number) {
                FaceFieldInput.number(label, words: PartFace.amount(value),
                                      increment: { changeNumber(number, direction: 1, control: control) },
                                      decrement: { changeNumber(number, direction: -1, control: control) })
                .focused(focus, equals: .control(item)).disabled(session.held(item))
            }
        } else if let iso = control.date {
            switch parsedDate(sent ?? iso) {
            case .success(let date):
                FaceFieldInput.date(label, value: Binding(get: { date }, set: { set($0.ISO8601Format(), control) }))
                    .focused(focus, equals: .control(item)).disabled(session.held(item))
            case .failure(let failure): Text("The date is unreadable: " + failure.localizedDescription).foregroundStyle(.red)
            }
        } else if let on = control.on {
            FaceFieldInput.toggle(label, value: Binding(get: { sent.map { $0 == "on" } ?? on }, set: { set($0 ? "on" : "off", control) }))
                .focused(focus, equals: .control(item))
                .disabled(session.held(item))
        } else if let options = control.options {
            FaceFieldInput.choice(label, options: options,
                                  value: Binding(get: { sent ?? control.selected ?? "" }, set: { set($0, control) }), allowsEmpty: false)
            .focused(focus, equals: .control(item))
            .disabled(session.held(item))
        }
    }

    private func live(_ control: PartFace.Control) -> ((Double?) -> Bool)? {
        guard control.confirm?.isEmpty != false else { return nil }
        return { moved in
            session.drag(item, row: row.id, to: moved.map { String($0) }, call: moved.flatMap { control.settingCall(String($0)) },
                         door: door, revision: row.pageRevision)
        }
    }

    private func parsedDate(_ iso: String) -> Result<Date, any Error> {
        Result { try Date.ISO8601FormatStyle().parse(iso) }
    }

    private func changeNumber(_ number: PartFace.Control.Number, direction: Double, control: PartFace.Control) {
        guard let current = numberValue(number) else { return }
        let value = current + direction * (number.step ?? 1)
        guard value.isFinite, number.min.map({ value >= $0 }) != false, number.max.map({ value <= $0 }) != false else { return }
        set(String(value), control)
    }

    private var answers: [PartFace.Action] {
        let drawn = actions.contains { $0.aside != true } ? actions.filter { $0.aside != true } : actions
        guard let lead = primary, drawn.contains(where: { $0.id == lead.id }) else { return drawn }
        return [lead] + drawn.filter { $0.id != lead.id }
    }

    @ViewBuilder private var actionStrip: some View {
        if whole {
            FaceFlow(spacing: 8) {
                ForEach(answers) { action in
                    stripButton(action).focused(focus, equals: .action(item, action.id))
                }
                let rest = actions.filter { action in !answers.contains { $0.id == action.id } }
                if !rest.isEmpty { moreMenu(rest) }
            }
            .controlSize(.small)
        } else {
            ViewThatFits(in: .horizontal) {
                stripButtons(compact && answers.count > 3 ? Array(answers.prefix(2)) : answers).fixedSize()
                stripButtons(Array(answers.prefix(2))).fixedSize()
                stripButtons(Array(answers.prefix(1))).fixedSize()
                moreMenu(actions)
            }
            .controlSize(.small)
        }
    }

    private func stripButtons(_ shown: [PartFace.Action]) -> some View {
        HStack(spacing: 8) {
            ForEach(shown) { action in
                stripButton(action).focused(focus, equals: .action(item, action.id))
            }
            let rest = actions.filter { action in !shown.contains { $0.id == action.id } }
            if !rest.isEmpty { moreMenu(rest) }
        }
        .lineLimit(1)
    }

    private func stripButton(_ action: PartFace.Action) -> some View {
        let leads = action.id == primary?.id && action.aside != true && row.tone == .attention
        return actionButton(action).buttonStyle(FaceActionButtonStyle(fill: leads ? style.answer ?? .accentColor : nil))
            .ownControl(OwnControlName.lever(action.id))
    }

    private func moreMenu(_ rest: [PartFace.Action]) -> some View {
        Menu { ForEach(rest) { action in actionButton(action) } } label: { Text(Image(systemName: "ellipsis")) }
            .menuStyle(.button).buttonStyle(FaceActionButtonStyle(fill: nil)).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(Text("More actions"))
            .focused(focus, equals: .actionMenu(item))
            #if os(macOS)
            .help(rest.map(\.label).joined(separator: ", "))
            #endif
    }

    private func actionButton(_ action: PartFace.Action) -> some View {
        Button(action.label + (action.unavailable.map { " (unavailable: " + $0 + ")" } ?? "")) { perform(action) }
            .disabled(session.held(item) || action.unavailable != nil)
    }

    @ViewBuilder private var menu: some View {
        if let link = row.open { Button(row.title) { door.open(link) } }
        ForEach(actions) { action in actionButton(action) }
        if pendingOperation != nil { Button(door.cancellationLabel) { session.cancel(item) } }
        groupCancels
        Divider()
        Button("Copy") { copy() }
    }

    @ViewBuilder private var accessibleActions: some View {
        if let link = row.open { Button(row.title) { door.open(link) } }
        ForEach(actions) { action in actionButton(action) }
        if pendingOperation != nil { Button(door.cancellationLabel) { session.cancel(item) } }
        groupCancels
        Button("Copy") { copy() }
    }

    @ViewBuilder private var groupCancels: some View {
        ForEach(row.group.filter { session.held(childItem($0)) }) { child in
            Button(door.cancellationLabel + " — " + child.title) { session.cancel(childItem(child)) }
        }
    }

    @discardableResult private func activate() -> Bool {
        if let link = row.open { door.open(link); return true }
        if let primary { perform(primary); return true }
        return false
    }

    private func perform(_ action: PartFace.Action) {
        guard !session.held(item), action.unavailable == nil else { return }
        if action.role == .destructive {
            pendingConfirmation = .init(source: .row(confirmationSource), title: action.label + " — " + row.title,
                                        label: action.label, role: .destructive) { run(action) }
        } else { run(action) }
    }

    private func run(_ action: PartFace.Action) {
        if let link = action.open { door.open(link) }
        else { submit(action.id, nil, action.call) }
    }

    private func set(_ value: String, _ control: PartFace.Control) {
        guard !session.held(item) else { return }
        let call = control.settingCall(value)
        if let question = control.confirm, !question.isEmpty {
            pendingConfirmation = .init(source: .control(confirmationSource), title: question, label: "Change", role: nil) {
                submit("set", value, call)
            }
        } else { submit("set", value, call) }
    }

    private func dismissConfirmation(_ source: FaceConfirmations.Source) {
        if pendingConfirmation?.source == source { pendingConfirmation = nil }
    }

    private func submit(_ action: String, _ value: String?, _ call: PartFace.Call?) {
        session.submit(item, row: row.id, action: action, value: value, call: call, door: door,
                       expectedPageRevision: row.pageRevision)
    }

    @ViewBuilder private var outcomeView: some View {
        if pill, let reason = primary?.unavailable { Text(reason).font(style.detail).foregroundStyle(.secondary) }
        outcome(row, item, word: nil)
        ForEach(row.group) { child in outcome(child, childItem(child), word: child.title) }
    }

    @ViewBuilder private func outcome(_ row: PartFace.Row, _ item: FaceItemID, word: String?) -> some View {
        let named = word.map { $0 + ": " } ?? ""
        let name = word.map { self.row.title + " · " + $0 } ?? row.title
        if let refusal = session[row: item.stateKey]?.refusal { Text(named + refusal.localizedDescription).foregroundStyle(.red).textSelection(.enabled) }
        if let operation = session.operation(for: item.stateKey) {
            if let outcome = operation.outcome, !operation.checking {
                if let failure = outcome.failure {
                    Text(named + failure.localizedDescription).foregroundStyle(.red).textSelection(.enabled)
                    if let words = outcome.words { Text(words).foregroundStyle(.secondary).textSelection(.enabled) }
                    ForEach((failure.fields ?? [:]).keys.sorted(), id: \.self) { field in
                        if let words = failure.fields?[field] { Text(field + ": " + words).foregroundStyle(.red) }
                    }
                }
                if outcome.unresolved {
                    Text(named + (outcome.effects == .unknown ? "Not sure that went through. Check before trying again."
                        : "Not finished yet. Check before trying again."))
                        .foregroundStyle(.secondary)
                    if let words = outcome.words { Text(words).foregroundStyle(.secondary).textSelection(.enabled) }
                    Button("Check") { session.check(item, door: door) }.buttonStyle(FaceActionButtonStyle(fill: nil))
                }
                if let undo = outcome.undo, !session.held(item) {
                    Button(word.map { "Undo " + $0 } ?? "Undo") {
                        session.submit(item, row: row.id, action: "undo", value: nil, call: undo, door: door,
                                       undoOf: operation.submission.id, expectedPageRevision: row.pageRevision)
                    }.buttonStyle(FaceActionButtonStyle(fill: nil))
                }
            } else {
                #if !os(macOS)
                HStack {
                    ProgressView().controlSize(.small)
                    Text(operation.cancelling ? "Waiting on cancellation — " + name
                        : "Waiting on " + (operation.checking ? "current state — " : "") + name)
                    Button(door.cancellationLabel) { session.cancel(item) }.disabled(operation.cancelling).buttonStyle(.plain)
                }
                #endif
            }
        }
    }

    private func copy() {
        #if os(macOS)
        MacClipboard.copyForUser(text)
        #elseif os(iOS)
        UIPasteboard.general.string = text
        #endif
    }
}
