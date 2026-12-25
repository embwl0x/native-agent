import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `CommandPalette.swift` | The window and HUD palette, opening a result on Return, with explicit actions on active Desk rows, the shared note editor and a version checked close |

private enum DeskChoice: String, CaseIterable {
    case note = "Note", putOff = "Put off…", close = "Close"

    var key: Character {
        switch self {
        case .note: "n"
        case .putOff: "p"
        case .close: "c"
        }
    }
}

struct CommandPaletteView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.pageSheetRoom) private var room
    let model: CommandPaletteModel
    @Binding var isPresented: Bool
    @State private var note: String?
    @State private var closing: String?
    @State private var archive: DocumentSubject.ArchivedPassage?

    var body: some View {
        let shown = model.shown
        VStack(spacing: 0) {
            if let note {
                DeskFaceNoteSheet(handle: note, onDone: { self.note = nil })
            } else if let archive {
                Button("Back to results") { self.archive = nil }.padding(NativeAgentSpacing.md)
                FaceDocumentReader(identity: archive, presentation: { _ in
                    try await appModel.documentPresentation(.archivedMessage(archive))
                }).padding(NativeAgentSpacing.lg).scrollsInPlace()
            } else {
                CommandPaletteField(model: model, submit: commitMarked)
                CommandPaletteList(shown: shown, selection: model.selection, closing: closing != nil, onCommit: commit, choose: choose)
                    .overlay(alignment: .topLeading) { empty(shown) }
                CommandPaletteStatus(model: model, closing: closing)
            }
        }
        .frame(width: min(ShellSheetSize.reading.minimum.width, room?.size?.width ?? .infinity)).houseSheet()
        .background {
            if note == nil {
                KeyCatcher(
                    onMoveUp: { if archive == nil { move(-1) } },
                    onMoveDown: { if archive == nil { move(1) } },
                    onEscape: { if archive != nil { archive = nil } else { isPresented = false } }
                )
            }
            CommandPaletteReader(model: model)
        }
        .transformEnvironment(\.faceObservationIssue) { [unread = model.observationIssue] in if let unread { $0 = unread } }
        .safeAreaInset(edge: .bottom) {
            if let unread = model.observationIssue { FaceObservationIssue(text: unread) }
        }
        .onChange(of: model.arrival) { _, match in
            if let match, archive == nil, note == nil { commit(match) }
        }
    }

    @ViewBuilder private func empty(_ shown: CommandPaletteModel.Reading) -> some View {
        if shown.rows.isEmpty {
            switch shown.state {
            case .waiting(let on): ShellLoadingState(text: "Waiting on " + on + "…").padding(.horizontal, NativeAgentSpacing.md)
            case .ready where shown.searching: ShellLoadingState(text: "Searching…").padding(.horizontal, NativeAgentSpacing.md)
            case .ready:
                NativeEmptyState(title: shown.failures.isEmpty ? "Nothing matches" : "I couldn't search everywhere",
                                 detail: shown.failures.isEmpty ? "Try fewer or different words." : "What I couldn't read is listed below.",
                                 inset: NativeAgentSpacing.md)
            default: FaceReadStatus(state: shown.state).padding(.horizontal, NativeAgentSpacing.md)
            }
        }
    }

    private func move(_ delta: Int) {
        let shown = model.shown, rows = shown.rows
        guard !rows.isEmpty else { return }
        let marked = shown.marked(model.selection.id)
        let current = rows.firstIndex { $0.id == marked?.id }
        model.selection.move(to: rows[min(max((current ?? (delta > 0 ? -1 : 1)) + delta, 0), rows.count - 1)].id)
    }

    private func commitMarked() {
        guard isPresented, archive == nil, note == nil, let match = model.returnPressed() else { return }
        commit(match)
    }

    private func commit(_ match: CommandPaletteModel.Match) {
        guard isPresented else { return }
        guard let target = match.target else {
            HUDController.shared.commitCommand(match.id)
            return
        }
        HUDController.shared.preparePaletteLanding(target)
        open(target, searched: model.query.trimmingCharacters(in: .whitespacesAndNewlines))
        if archive == nil { isPresented = false }
    }

    private func choose(_ choice: DeskChoice, _ match: CommandPaletteModel.Match) {
        guard isPresented, closing == nil, let target = match.target, case .desk(let handle, let version?) = target else { return }
        switch choice {
        case .note: note = handle
        case .putOff:
            HUDController.shared.preparePaletteLanding(target)
            openDesk(handle, putOff: true)
            isPresented = false
        case .close:
            model.issue = nil
            model.done = nil
            closing = match.row.title
            Task {
                defer { closing = nil }
                do {
                    let reply = try await appModel.client.act(.deskCommand(.init(command: "close", handle: handle,
                        arguments: ["expected_updated_at": .string(version)])))
                    var words = "Closed “" + match.row.title + "”."
                    if case .object(let receipt) = try FaceWindowReply.value(reply), case .string(let confirmation)? = receipt["confirmation"] {
                        words = confirmation
                    }
                    if isPresented { model.done = words }
                    else { appModel.systemToasts.push(success: words, autoDismissAfter: nil) }
                } catch {
                    if isPresented { model.issue = error.localizedDescription }
                    else { appModel.systemToasts.push(error: error.localizedDescription, autoDismissAfter: nil) }
                }
            }
        }
    }

    private func open(_ target: FacePaletteTarget, searched query: String) {
        switch target {
        case .page(let raw):
            if let page = SidebarItem(rawValue: raw), page != .ownPage {
                ApplicationLifetime.shared.request(.sidebar(page))
            } else if let page = SurfaceLayout.ownPage("rail", raw) {
                ApplicationLifetime.shared.request(.ownPage(page))
            } else { say(missingPage(raw)) }
        case .tab(let raw, let tab):
            guard let page = SidebarItem(rawValue: raw) else { return say(missingPage(raw)) }
            route(page, tab: tab)
        case .setting(let id, let raw, let tab):
            guard let page = QuietPages.page(named: raw) else { return say(missingPage(raw)) }
            let home = SidebarItem.shellHome(for: page.item)
            route(home?.parent ?? page.item, tab: tab ?? home?.tab)
            if page.item != .chat { appModel.pageSessions.page(SidebarItem.doorPage(page.item) ?? page.id).seek(setting: id) }
        case .archived(let passage): archive = passage
        case .conversation(let id, let message):
            follow { try await MacFaceLinks.follow(.init(page: "chat", item: nil, session: id, message: message,
                passage: message == nil ? nil : query)) }
        case .newConversation:
            appModel.startConversation()
            ApplicationLifetime.shared.request(.sidebar(.chat))
        case .refresh(let scope):
            if scope == .panel(SidebarItem.activity.rawValue) { ApplicationLifetime.shared.request(.sidebar(.activity)) }
            follow { try FaceWindowReply.check(await appModel.client.act(.refresh(scope))) }
        case .desk(let handle, _): openDesk(handle)
        case .memory(let id): ApplicationLifetime.shared.request(.savedThing(.memory(id)))
        case .dream(let date): ApplicationLifetime.shared.request(.savedThing(.dream(date)))
        case .helperResult(let bot, let entry):
            ApplicationLifetime.shared.request(.thread(.helper(bot.uuidString, entry: entry.uuidString)))
        }
    }

    private func openDesk(_ handle: String, putOff: Bool = false) {
        ApplicationLifetime.shared.request(.sidebar(.desk))
        follow {
            try FaceWindowReply.check(await appModel.client.act(.deskCommand(.init(command: "open", handle: handle, arguments: [:]))))
            guard putOff else { return }
            var face = appModel.face.slot(.page("desk")).value(as: PartFaceSnapshot.self)?.drawnFace
            guard let selected = FacePageView.takeOpen(from: &face), selected.id == "page:desk/" + handle,
                  let choice = selected.face.allRows.first(where: { $0.id.hasPrefix("item-action:defer:") }) else {
                throw PartCallError(code: "desk_defer_unavailable", message: "I couldn't find the choices for putting this item off.")
            }
            appModel.pageSessions.page("desk/" + selected.id).seek(row: choice.id)
        }
    }

    private func route(_ page: SidebarItem, tab: String?) {
        do { try SettingsLink.route(page, tab: tab) } catch { say(error) }
    }

    private func follow(_ act: @escaping @MainActor () async throws -> Void) {
        Task { do { try await act() } catch { say(error) } }
    }

    private func say(_ error: any Error) { appModel.systemToasts.push(error: error.localizedDescription) }

    private func missingPage(_ name: String) -> PartCallError {
        .init(code: "palette_page_unavailable", message: "This search destination is absent from the window: " + name)
    }
}

private struct CommandPaletteStatus: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: CommandPaletteModel
    let closing: String?

    var body: some View {
        let shown = model.shown, line = self.line
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            if !shown.rows.isEmpty { FaceReadStatus(state: shown.state) }
            ForEach(shown.failures.keys.sorted(), id: \.self) { source in
                if let failure = shown.failures[source] { Text(failure.localizedDescription).foregroundStyle(ShellInk.trouble) }
            }
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.lg) {
                Text(line.words).foregroundStyle(line.trouble ? AnyShapeStyle(ShellInk.trouble) : AnyShapeStyle(ShellInk.quiet))
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                Text(count(shown))
                    .fixedSize()
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText(value: Double(shown.count)))
                    .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: shown.count)
            }
        }
        .font(ShellType.caption).foregroundStyle(ShellInk.quiet)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(NativeAgentSpacing.md)
        .onChange(of: closing == nil ? model.issue ?? model.done : nil) { _, words in
            if let words { AccessibilityNotification.Announcement(words).post() }
        }
    }

    private var line: (words: String, trouble: Bool) {
        if let closing { return ("Closing “" + closing + "”…", false) }
        if let issue = model.issue { return (issue, true) }
        if let done = model.done { return (done, false) }
        guard let match = model.shown.marked(model.selection.id) else { return ("", false) }
        switch match.target {
        case nil, .newConversation?, .refresh?: return ("↩ " + match.row.title, false)
        default: break
        }
        return ("↩ opens “" + match.row.title + "”", false)
    }

    private func count(_ shown: CommandPaletteModel.Reading) -> String {
        if shown.searching || shown.isWaiting { return "Searching…" }
        if shown.count == 1 { return "1 result" }
        if shown.count > shown.rows.count { return "First \(shown.rows.count) of \(shown.count) results" }
        return "\(shown.count) results"
    }
}

private struct CommandPaletteList: View {
    private static let height: CGFloat = 360
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let shown: CommandPaletteModel.Reading
    let selection: CommandPaletteSelection
    let closing: Bool
    let onCommit: (CommandPaletteModel.Match) -> Void
    let choose: (DeskChoice, CommandPaletteModel.Match) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let marked = shown.marked(selection.id)?.id
                    ForEach(shown.rows) { match in
                        CommandPaletteRow(match: match, selection: selection, isSelected: match.id == marked, closing: closing,
                                          onCommit: { onCommit(match) }, choose: { choose($0, match) })
                            .id(match.id)
                    }
                }
            }
            .frame(height: Self.height)
            .onChange(of: selection.reveals) {
                guard let row = selection.reveal else { return }
                withAnimation(selection.id == nil ? nil : Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion)) {
                    proxy.scrollTo(row)
                }
            }
        }
    }
}

private struct CommandPaletteRow: View {
    @Environment(\.hudInk) private var hud
    let match: CommandPaletteModel.Match
    private var row: PartFace.Row { match.row }
    let selection: CommandPaletteSelection
    let isSelected: Bool
    let closing: Bool
    let onCommit: () -> Void
    let choose: (DeskChoice) -> Void

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Button(action: onCommit) {
                HStack {
                    VStack(alignment: .leading, spacing: NativeAgentSpacing.hair) {
                        Text(row.title).font(ShellType.labelMedium).lineLimit(1)
                        if let detail = row.detail { Text(detail).font(ShellType.caption).foregroundStyle(ShellInk.quiet).lineLimit(2) }
                    }
                    Spacer()
                    if let state = row.value { Text(state).font(ShellType.caption).foregroundStyle(ShellInk.quiet) }
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            if case .desk(_, .some)? = match.target {
                ForEach(DeskChoice.allCases, id: \.self) { choice in
                    Button(choice.rawValue) { choose(choice) }
                        .font(ShellType.caption)
                        .buttonStyle(.shellPlain)
                        .fixedSize()
                        .keyboardShortcut(isSelected ? KeyboardShortcut(KeyEquivalent(choice.key), modifiers: [.control, .command]) : nil)
                        .accessibilityLabel(choice.rawValue + " “" + row.title + "”")
                        .help(choice.rawValue + " (⌃⌘" + String(choice.key).uppercased() + ")")
                        .disabled(closing)
                }
            }
        }
        .padding(.horizontal, NativeAgentSpacing.sm).padding(.vertical, NativeAgentSpacing.sm)
        .background(fill, in: RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous))
        .padding(.horizontal, NativeAgentSpacing.xs)
        .accessibilityElement(children: .contain)
        .onContinuousHover { phase in
            if commandPaletteShouldAdoptHover(phase.isActive, eventType: NSApp.currentEvent?.type), selection.id != row.id {
                selection.id = row.id
            }
        }
    }

    private var fill: AnyShapeStyle {
        guard isSelected else { return AnyShapeStyle(Color.clear) }
        return hud ? AnyShapeStyle(ForegroundStyle().opacity(HUDGlass.wash)) : AnyShapeStyle(NativeAgentShell.softFill)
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
                  (paletteWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true,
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
