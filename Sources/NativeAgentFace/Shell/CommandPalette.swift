import Foundation
import Observation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `CommandPalette.swift` | Finished global and Desk search results; mounted keyboard navigation |

@MainActor
@Observable
private final class CommandPaletteSelection {
    var id: String?
    var scrollTarget: String?
    var scrollToken = 0

    func reset() {
        id = nil
        scrollTarget = nil
    }

    func scrollTo(_ rowID: String) {
        id = rowID
        scrollTarget = rowID
        scrollToken &+= 1
    }
}

struct CommandPaletteView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isPresented: Bool
    var desk: DeskPaletteScope? = nil
    @State private var viewID = UUID()
    @State private var query = ""
    @State private var selection = CommandPaletteSelection()
    @State private var issue: String?
    @State private var pendingCommitQuery: String?
    @State private var committing = false
    @State private var mounted = true
    @FocusState private var fieldFocused: Bool
    private struct Reading: Equatable {
        let query: String
        let rows: [PartFace.Row]
        let commands: [DeskCommandRequest]
        let selectedHandle: String?
        let state: FaceReadState?
        let targets: [String: FacePaletteTarget]
    }

    private var palette: PaletteFace? {
        appModel.face.slot(.palette(viewID)).value(as: PaletteFace.self)
    }
    private var deskPalette: DeskPaletteFace? {
        appModel.face.slot(.deskPalette(viewID)).value(as: DeskPaletteFace.self)
    }
    private var rows: [PartFace.Row] {
        if desk != nil {
            guard let value = deskPalette, value.query == query else { return [] }
            return value.rows
        }
        guard let value = palette, value.query == query else { return [] }
        return value.ranks.flatMap { $0 }
    }
    private var readState: FaceReadState? {
        if desk != nil {
            guard let value = deskPalette, value.query == query else { return .waiting(on: "Desk search") }
            return value.state
        }
        guard let value = palette, value.query == query else { return .waiting(on: "search") }
        return value.state
    }
    private var commands: [DeskCommandRequest] {
        guard let value = deskPalette, value.query == query else { return [] }
        return value.commands
    }
    var body: some View {
        let shown = Reading(query: query, rows: rows, commands: commands, selectedHandle: deskPalette?.selectedHandle,
            state: readState, targets: palette?.query == query ? palette?.targets ?? [:] : [:])
        VStack(spacing: 0) {
            HStack(spacing: NativeAgentSpacing.sm) {
                Image(systemName: "magnifyingglass").foregroundStyle(NativeAgentShell.secondary)
                TextField(desk == nil ? "Jump to anything…" : "Find anything — or type close, defer or note", text: $query)
                    .textFieldStyle(.plain).font(ShellType.body).focused($fieldFocused)
                    .onSubmit {
                        guard !committing else { return }
                        if shown.state == .ready { commitCurrent(shown) }
                        else { pendingCommitQuery = query }
                    }
                if !query.isEmpty {
                    Button { query = ""; fieldFocused = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.shellGlyph).help("Clear").accessibilityLabel("Clear search")
                }
            }.padding(NativeAgentSpacing.md)
            Divider()
            if desk != nil, let command = shown.commands.first {
                CommandPaletteBanner(
                    command: command.command,
                    verbOnly: verbOnly(shown),
                    selectedHandle: shown.selectedHandle,
                    rows: shown.rows,
                    selection: selection
                )
                .font(ShellType.label).foregroundStyle(NativeAgentShell.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, NativeAgentSpacing.md).padding(.vertical, NativeAgentSpacing.sm)
                Divider()
            }
            switch shown.state {
            case .waiting(let on)?: ShellLoadingState(text: "Waiting on " + on + "…").padding(.horizontal, NativeAgentSpacing.md)
            case nil: ShellLoadingState(text: "Waiting…").padding(.horizontal, NativeAgentSpacing.md)
            default: FaceReadStatus(state: shown.state).padding(.horizontal, NativeAgentSpacing.md)
            }
            if let issue { Text(issue).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled).padding(NativeAgentSpacing.md) }
            if desk == nil, palette?.query == shown.query, let failures = palette?.sourceFailures {
                ForEach(failures.keys.sorted(), id: \.self) { source in
                    if let failure = failures[source] { Text(failure.localizedDescription).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).padding(.horizontal, NativeAgentSpacing.md) }
                }
            }
            if shown.rows.isEmpty, shown.state == .ready {
                if desk == nil, palette?.query == shown.query, palette?.sourceFailures.isEmpty == false {
                    NativeEmptyState(title: "I couldn't search everywhere", detail: "What I couldn't read is listed above.")
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    NativeEmptyState(title: "Nothing matches", detail: "Try fewer or different words.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            CommandPaletteRows(rows: shown.rows, selection: selection, committing: committing) { row in
                commit(row, from: shown)
            }
            Divider()
            HStack {
                Text(committing ? "Opening…" : "↑↓ Navigate   ↩ Open   Esc Close")
                Spacer()
                Text(shown.rows.count == 1 ? "1 result" : "\(shown.rows.count) results")
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText(value: Double(shown.rows.count)))
                    .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: shown.rows.count)
            }.font(ShellType.caption).foregroundStyle(NativeAgentShell.secondary).padding(NativeAgentSpacing.md)
        }
        .disabled(committing)
        .allowsHitTesting(!committing)
        .interactiveDismissDisabled(committing)
        .frame(width: 560).houseSheet()
        .background(KeyCatcher(
            onMoveUp: { move(-1, in: shown.rows) },
            onMoveDown: { move(1, in: shown.rows) },
            onEscape: { if !committing { isPresented = false } }
        ))
        .onAppear { mounted = true; fieldFocused = true }
        .onDisappear { mounted = false }
        .onChange(of: query) { selection.reset(); issue = nil; pendingCommitQuery = nil }
        .onChange(of: shown) { _, value in
            if pendingCommitQuery == value.query, value.state == .ready {
                pendingCommitQuery = nil
                commitCurrent(value)
            }
        }
        .modifier(FaceObservation(demand: desk == nil
            ? .palette(view: viewID, query: query) : .deskPalette(view: viewID, query: query)))
    }

    private func move(_ delta: Int, in rows: [PartFace.Row]) {
        guard !committing, !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == selection.id }
        let next = min(max((current ?? (delta > 0 ? -1 : 1)) + delta, 0), rows.count - 1)
        selection.scrollTo(rows[next].id)
    }

    private func verbOnly(_ shown: Reading) -> Bool {
        guard let command = shown.commands.first else { return false }
        return shown.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == command.command
    }

    private func commitCurrent(_ shown: Reading) {
        guard shown.state == .ready, shown.query == query else { issue = "The search hasn't finished yet. Choose a result once it has."; return }
        if desk != nil, verbOnly(shown) {
            guard let handle = shown.selectedHandle, let row = shown.rows.first(where: { $0.id == handle }) else {
                issue = "Select the Desk item before submitting this command."
                return
            }
            commit(row, from: shown)
            return
        }
        if let row = shown.rows.first(where: { $0.id == selection.id }) ?? shown.rows.first { commit(row, from: shown) }
    }

    private func commit(_ row: PartFace.Row, from shown: Reading) {
        guard !committing else { return }
        guard shown.state == .ready, shown.query == query else { issue = "The search hasn't finished yet. Choose a result once it has."; return }
        committing = true
        selection.id = row.id
        if let desk {
            if let command = shown.commands.first(where: { $0.handle == row.id }) {
                desk.onCommand(command)
            } else {
                desk.onSelect(row.id)
            }
            isPresented = false
            return
        }
        Task {
            defer { if mounted { committing = false } }
            do {
                guard let target = shown.targets[row.id] else {
                    throw PartCallError(code: "palette_destination_missing", message: "This search row has no supplied destination.")
                }
                try await open(target)
                if mounted { isPresented = false }
            } catch { if mounted { issue = error.localizedDescription } }
        }
    }

    private func open(_ target: FacePaletteTarget) async throws {
        switch target {
        case .page(let raw):
            if let page = SidebarItem(rawValue: raw), page != .ownPage {
                ApplicationLifetime.shared.request(.sidebar(page))
            } else if let page = SurfaceLayout.ownPage("rail", raw) {
                ApplicationLifetime.shared.request(.ownPage(page))
            } else { throw missingPage(raw) }
        case .tab(let raw, let tab):
            guard let page = SidebarItem(rawValue: raw) else { throw missingPage(raw) }
            try SettingsLink.route(page, tab: tab)
        case .setting(let raw, let tab):
            guard let page = QuietPages.page(named: raw) else { throw missingPage(raw) }
            let home = SidebarItem.shellHome(for: page.item)
            try SettingsLink.route(home?.parent ?? page.item, tab: tab ?? home?.tab)
        case .conversation(let id, let message):
            try await MacFaceLinks.follow(.init(page: "chat", item: nil, session: id, message: message,
                passage: message == nil ? nil : query.trimmingCharacters(in: .whitespacesAndNewlines)), appModel: appModel)
        case .newConversation:
            _ = try await appModel.createFaceConversation()
            ApplicationLifetime.shared.request(.sidebar(.chat))
        case .refresh(let scope):
            try FaceWindowReply.check(await appModel.client.act(.refresh(scope)))
            if scope == .panel(SidebarItem.activity.rawValue) { ApplicationLifetime.shared.request(.sidebar(.activity)) }
        case .desk(let handle):
            try FaceWindowReply.check(await appModel.client.act(.deskCommand(.init(command: "open", handle: handle, arguments: [:]))))
            ApplicationLifetime.shared.request(.sidebar(.desk))
        case .memory(let id): ApplicationLifetime.shared.request(.savedThing(.memory(id)))
        case .dream(let date): ApplicationLifetime.shared.request(.savedThing(.dream(date)))
        case .helperResult(let bot, let entry): ApplicationLifetime.shared.request(.savedThing(.botReply(botID: bot, entryID: entry)))
        }
    }

    private func missingPage(_ name: String) -> PartCallError {
        .init(code: "palette_page_unavailable", message: "This search destination is absent from the window: " + name)
    }
}

private struct CommandPaletteBanner: View {
    let command: String
    let verbOnly: Bool
    let selectedHandle: String?
    let rows: [PartFace.Row]
    let selection: CommandPaletteSelection

    var body: some View {
        let target: PartFace.Row? = if verbOnly {
            rows.first { $0.id == selectedHandle }
        } else {
            rows.first { $0.id == selection.id } ?? rows.first
        }
        Text(text(for: target))
    }

    private func text(for target: PartFace.Row?) -> String {
        guard let target else { return "Select the Desk item before submitting this command, or type part of its title." }
        switch command {
        case "close": return "Enter closes “" + target.title + "”."
        case "defer": return "Enter selects “" + target.title + "” and opens its park choices."
        case "note": return "Enter selects “" + target.title + "” and opens the note editor."
        default: return "This command is not recognized."
        }
    }
}

private struct CommandPaletteRows: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let rows: [PartFace.Row]
    let selection: CommandPaletteSelection
    let committing: Bool
    let onCommit: (PartFace.Row) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows, id: \.id) { row in
                        CommandPaletteRow(row: row, selection: selection, committing: committing) {
                            onCommit(row)
                        }
                        .id(row.id)
                    }
                }
            }.frame(maxHeight: 360)
            .onChange(of: selection.scrollToken) { _, _ in
                if let id = selection.scrollTarget, id == selection.id {
                    withAnimation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }
}

private struct CommandPaletteRow: View {
    let row: PartFace.Row
    let selection: CommandPaletteSelection
    let committing: Bool
    let onCommit: () -> Void

    var body: some View {
        let isSelected = selection.id == row.id
        HStack(spacing: NativeAgentSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(ShellType.labelMedium).lineLimit(1)
                if let detail = row.detail { Text(detail).font(ShellType.caption).foregroundStyle(NativeAgentShell.secondary).lineLimit(2) }
            }
            Spacer()
            if let state = row.value { Text(state).font(ShellType.caption).foregroundStyle(NativeAgentShell.secondary) }
        }
        .padding(.horizontal, NativeAgentSpacing.md).padding(.vertical, NativeAgentSpacing.sm)
        .background(isSelected ? NativeAgentShell.softFill : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onCommit)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onCommit)
        .onContinuousHover { phase in
            if !committing, commandPaletteShouldAdoptHover(phase.isActive, eventType: NSApp.currentEvent?.type), selection.id != row.id {
                selection.id = row.id
            }
        }
    }
}

func commandPaletteIsBareKeyEvent(_ flags: NSEvent.ModifierFlags) -> Bool {
    flags.intersection(.deviceIndependentFlagsMask)
        .subtracting([.function, .numericPad])
        .isEmpty
}

@MainActor
func commandPaletteShouldAdoptHover(
    _ hovering: Bool,
    eventType: NSEvent.EventType?
) -> Bool {
    guard hovering else { return false }
    switch eventType {
    case .mouseMoved, .leftMouseDragged:
        return true
    default:
        return false
    }
}

private extension HoverPhase {
    var isActive: Bool {
        if case .active = self { return true }
        return false
    }
}

private struct KeyCatcher: NSViewRepresentable {
    var onMoveUp: () -> Void
    var onMoveDown: () -> Void
    var onEscape: () -> Void

    func makeNSView(context: Context) -> KeyCatcherView {
        let view = KeyCatcherView()
        view.onMoveUp = onMoveUp
        view.onMoveDown = onMoveDown
        view.onEscape = onEscape
        return view
    }

    func updateNSView(_ nsView: KeyCatcherView, context: Context) {
        nsView.onMoveUp = onMoveUp
        nsView.onMoveDown = onMoveDown
        nsView.onEscape = onEscape
    }

    static func dismantleNSView(_ nsView: KeyCatcherView, coordinator: ()) {
        nsView.dismantle()
    }
}

final class KeyCatcherView: NSView {
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    var onEscape: (() -> Void)?

    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            install()
        } else {
            uninstall()
        }
    }

    func dismantle() {
        uninstall()
    }

    private func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            let paletteWindow = self.window
            guard event.window === paletteWindow,
                  paletteWindow?.isKeyWindow == true,
                  commandPaletteIsBareKeyEvent(event.modifierFlags) else { return event }
            switch event.keyCode {
            case 126:
                self.onMoveUp?()
                return nil
            case 125:
                self.onMoveDown?()
                return nil
            case 53:
                self.onEscape?()
                return nil
            default:
                return event
            }
        }
    }

    private func uninstall() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

}
