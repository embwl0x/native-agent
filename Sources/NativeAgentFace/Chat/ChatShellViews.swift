import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `ChatShellViews.swift` | Shared header and the room column it and its notes sit in, conversation slot rows (a running one says so in place of its age, beside its origin; one whose pin could not be read marks it at rest), title selections, row-local relative age, the empty room's greeting and its chips, the conversation's waiting line, `chatNotice`, and the surface a transcript notice sits on (HUD glass inside the HUD) |


struct ShellRoomHeader: View {
    var name: String
    var status: ChatShellStatus
    var onNewChat: (() -> Void)? = nil
    var notes: InboxNotesCapsule? = nil
    var work: WorkPaneHeaderButton? = nil

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Text(name)
                .font(ShellType.columnTitle)
                .foregroundStyle(ShellInk.text)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)

            if let onNewChat {
                Button("New", action: onNewChat)
                    .buttonStyle(.shellPlain)
                    .font(ShellType.labelSemibold)
                    .help("New chat")
                    .accessibilityLabel("New chat")
                    .ownControl(.newChat)
            }

            Spacer(minLength: NativeAgentSpacing.md)

            work

            notes

            if status != .settled {
                Group {
                    if status.opensTrust {
                        Button {
                            SettingsLink.open(.trust)
                        } label: {
                            statusLabel
                        }
                        .buttonStyle(.shellPlain)
                        .help("Review permissions in Trust")
                        .accessibilityLabel("\(status.text). Open Trust")
                    } else {
                        statusLabel
                    }
                }
                .accessibilityIdentifier("chat.shell.status-dot")
                .padding(.leading, NativeAgentSpacing.xs)
            }
        }
        .frame(minHeight: NativeAgentShellLayout.columnHeaderMinHeight)
        .padding(.top, NativeAgentShellLayout.columnHeaderTopInset)
        .padding(.bottom, NativeAgentSpacing.xs)
    }

    private var statusLabel: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Circle().fill(status.color).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(status.text).font(ShellType.label).foregroundStyle(ShellInk.quiet).lineLimit(1)
        }
    }
}

private struct ShellRoomColumn: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, NativeAgentShellLayout.roomGutter)
            .frame(maxWidth: NativeAgentShellLayout.roomColumn, alignment: .topLeading)
            .padding(.leading, NativeAgentShellLayout.roomLeadingInset)
            .padding(.trailing, NativeAgentShellLayout.roomTrailingInset)
            .frame(maxWidth: .infinity, alignment: NativeAgentShellLayout.roomAlignment)
    }
}

extension View {
    func shellRoomColumn() -> some View {
        modifier(ShellRoomColumn())
    }
}


struct ShellConversationRow: View {
    var face: SessionRowFace
    var selected: Bool
    var onTogglePin: () -> Void = {}

    @State private var hovering = false
    @FocusState private var pinFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let title = face.title
        let pinned = face.isPinned == true
        let pinsKnown = face.isPinned != nil
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(ShellType.labelSemibold)
                .foregroundStyle(ShellInk.text)
                .lineLimit(1)
                .truncationMode(.tail)
            let preview = face.preview
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if !preview.isEmpty {
                    Text(preview)
                        .font(ShellType.label)
                        .foregroundStyle(ShellInk.quiet)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: NativeAgentSpacing.sm)
                        .layoutPriority(-1)
                }
                SessionRowAge(date: face.date, surface: face.surface, running: face.isRunning)
                    .font(ShellType.caption)
                    .foregroundStyle(ShellInk.quiet)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            if let issue = face.issue {
                Text(issue).font(ShellType.caption).foregroundStyle(NativeAgentShell.trouble)
                    .lineLimit(2).help(issue)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue((selected ? "Selected" : "Not selected") + (pinsKnown ? "" : ", pin state unknown"))
        .padding(.trailing, NativeAgentShellLayout.controlHeight + NativeAgentSpacing.xs)
        .frame(maxWidth: .infinity, minHeight: NativeAgentShellLayout.listRowHeight, alignment: .leading)
        .overlay(alignment: .trailing) {
            if pinsKnown {
                Button(action: onTogglePin) {
                    if pinned {
                        Image(systemName: "pin.fill")
                            .font(ShellType.labelMedium)
                            .foregroundStyle(ShellInk.text)
                    } else {
                        Image(systemName: "pin")
                            .font(ShellType.labelMedium)
                    }
                }
                .buttonStyle(.shellGlyph)
                .focused($pinFocused)
                .opacity(pinned || hovering || pinFocused ? 1 : 0)
                .animation(
                    Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion),
                    value: pinned || hovering || pinFocused
                )
                .allowsHitTesting(pinned || hovering || pinFocused)
                .help(pinned ? "Unpin" : "Pin to the top")
                .accessibilityLabel(pinned ? "Unpin conversation" : "Pin conversation to the top")
            } else {
                Image(systemName: "questionmark.circle")
                    .font(ShellType.labelMedium)
                    .foregroundStyle(ShellInk.faint)
                    .frame(width: NativeAgentShellLayout.controlHeight, height: NativeAgentShellLayout.controlHeight)
                    .contentShape(Rectangle())
                    .help("I couldn't read whether this conversation is pinned; see the list's read notice")
                    .accessibilityLabel("Pin state unknown")
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
        .accessibilityElement(children: .contain)
    }
}
struct ShellSessionFaceRow: View, Equatable {
    @Environment(AppModel.self) private var appModel
    let sessionID: String
    let selected: Bool
    let renaming: Bool
    let quietSelection: Bool
    let onPin: () -> Void
    let onUnpin: () -> Void
    let onRenameBegin: () -> Void
    let onRenameEnd: (String?) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID == rhs.sessionID && lhs.selected == rhs.selected && lhs.renaming == rhs.renaming
            && lhs.quietSelection == rhs.quietSelection
    }

    var body: some View {
        let face = appModel.face.slot(.session(sessionID)).value(as: SessionRowFace.self)
        if let face, face.isPresent {
            Group {
                if renaming {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: NativeAgentSpacing.sm) {
                            if face.isPinned == true {
                                Button("Unpin", action: onUnpin)
                                    .buttonStyle(.shellPlain)
                                    .font(ShellType.labelMedium)
                                    .help("Unpin conversation")
                            } else if face.isPinned == nil {
                                Text("Pin state unknown").font(ShellType.caption)
                            }
                            SessionRenameRow(sessionID: sessionID, title: face.title, onRenameEnd: onRenameEnd)
                        }
                        HStack(spacing: NativeAgentSpacing.sm) {
                            Text(face.preview)
                            SessionRowAge(date: face.date, surface: face.surface, running: face.isRunning)
                        }
                        .font(ShellType.caption).foregroundStyle(ShellInk.quiet).lineLimit(1)
                    }
                } else {
                    ShellConversationRow(face: face, selected: selected,
                        onTogglePin: {
                            if face.isPinned == true { onUnpin() }
                            else if face.isPinned == false { onPin() }
                        })
                }
            }
            .overlay(alignment: .leading) {
                if face.isUnread {
                    Circle().fill(NativeAgentShell.text).frame(width: 6, height: 6).offset(x: -7)
                        .accessibilityLabel("Unread messages")
                }
            }
            .overlay {
                if !renaming { SessionDragSource(sessionId: sessionID, sessionTitle: face.title) }
            }
            .contextMenu {
                if face.isPinned == true { Button("Unpin", systemImage: "pin.slash", action: onUnpin) }
                else if face.isPinned == false { Button("Pin conversation", systemImage: "pin", action: onPin) }
                else { Text("Pinned conversations unavailable") }
                Button("Rename chat", systemImage: "pencil", action: onRenameBegin)
                Divider()
                DetachedSessionMenu(sessionID: sessionID)
            }
            .listRowBackground(quietSelection
                ? RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous)
                    .fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor)).padding(.horizontal, NativeAgentSpacing.sm)
                : nil)
            .help("\(face.title)\n\nRight-click to rename, pin, or detach")
        } else {
            Text(face == nil ? "Waiting on this conversation…" : "Conversation removed")
                .font(ShellType.label).foregroundStyle(ShellInk.quiet)
        }
    }
}

private struct SessionRowAge: View {
    @Environment(\.chatStage) private var chatStage
    private var chatPageIsVisible: Bool { chatStage.shown }
    let date: Date?
    let surface: String
    var running = false

    @MainActor
    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    var body: some View {
        if running {
            working
        } else if let date, chatPageIsVisible {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                label(age(date, at: context.date))
            }
        } else {
            label(date.map { age($0, at: .now) } ?? "No time")
        }
    }

    @ViewBuilder
    private var working: some View {
        if !surface.isEmpty, surface != "Mac" {
            HStack(spacing: 0) {
                Text(surface)
                    .truncationMode(.tail)
                Text(" · Working…")
                    .fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(surface), working")
        } else {
            Text("Working…")
                .fixedSize()
        }
    }

    @ViewBuilder
    private func label(_ timeText: String) -> some View {
        if !surface.isEmpty, surface != "Mac" {
            ViewThatFits(in: .horizontal) {
                Text("\(surface) · \(timeText)")
                    .fixedSize()
                Text(surface)
                    .fixedSize()
                Text(surface)
                    .truncationMode(.tail)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(surface), \(timeText)")
        } else {
            Text(timeText)
                .fixedSize()
        }
    }

    private func age(_ date: Date, at now: Date) -> String {
        if now.timeIntervalSince(date) < 60 { return "now" }
        return Self.formatter.localizedString(for: date, relativeTo: now)
    }
}

struct SessionTitleLabel: View {
    @Environment(AppModel.self) private var appModel
    let sessionID: String

    var body: some View {
        Text(appModel.face.slot(.session(sessionID)).select("titleLabel", as: SessionRowFace.self) {
            guard let row = $0 else { return "Waiting on this conversation…" }
            return row.isPresent ? row.title : "Conversation removed"
        })
        .font(ShellType.label)
    }
}

struct SessionListEmptyNotice: View {
    @Environment(AppModel.self) private var appModel
    let searchQuery: String

    var body: some View {
        let loaded = appModel.face.slot(.sessionNavigation).select("indexLoaded", as: SessionNavigationFace.self) { $0?.hasLoadedIndex == true }
        let count = appModel.face.slot(.sessions).select("totalCount", as: SessionListFace.self) { $0?.allIDs.count }
        Group {
            if loaded, let count {
                Text(ChatSessionListEmptyStatePresentation.message(totalSessionCount: count, searchQuery: searchQuery))
            } else {
                Text("Waiting on the conversation list…")
            }
        }
        .font(ShellType.label).foregroundStyle(ShellInk.quiet)
    }
}


struct ShellEmptyRoom: View {
    var personaName: String
    var onSuggestion: (String) -> Void

    var body: some View {
        VStack(spacing: NativeAgentSpacing.md) {
            Text(ChatShellCopy.greetingTitle(personaName))
                .font(ShellType.display)
                .foregroundStyle(ShellInk.text)
            Text(ChatShellCopy.greetingDetail)
                .font(ShellType.body)
                .foregroundStyle(ShellInk.quiet)
                .multilineTextAlignment(.center)
                .frame(maxWidth: NativeAgentShellLayout.blurbWidth)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: NativeAgentSpacing.sm) { chips }
                VStack(spacing: NativeAgentSpacing.sm) { chips }
            }
            .padding(.top, NativeAgentSpacing.sm)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var chips: some View {
        ForEach(ChatShellCopy.greetingChips, id: \.self) { chip in
            Button {
                onSuggestion(chip)
            } label: {
                Text(chip)
                    .font(ShellType.label)
                    .foregroundStyle(ShellInk.text)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(GreetingChipStyle())
            .help("Start with: \(chip)")
        }
    }
}

private struct GreetingChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        GreetingChipBody(configuration: configuration)
    }
}

private struct GreetingChipBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous)
        let lift: Color = configuration.isPressed ? NativeAgentShell.pressedFill : hovering ? NativeAgentShell.quietFill : .clear
        configuration.label
            .padding(NativeAgentShellLayout.plateInsets)
            .background(lift, in: shape)
            .shellCard()
            .contentShape(shape)
            .onHover { hovering = $0 }
            .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: [hovering, configuration.isPressed])
    }
}

struct ChatWaitingLine: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.quietOffscreenRead) private var offscreen
    @Environment(\.chatStage) private var chatStage

    var body: some View {
        HStack(alignment: .top, spacing: NativeAgentSpacing.sm) {
            if !reduceMotion, !offscreen {
                ProgressView(value: chatStage.shown ? nil : 0.0).progressViewStyle(.circular).controlSize(.small)
            }
            Text(text)
                .font(ShellType.label)
                .foregroundStyle(ShellInk.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: NativeAgentShellLayout.controlHeight)
        .accessibilityElement(children: .combine)
        .padding(.horizontal, NativeAgentSpacing.md)
        .padding(.vertical, NativeAgentSpacing.xs)
        .chatNotice()
        .padding(.horizontal, NativeAgentSpacing.md)
        .padding(.top, NativeAgentSpacing.md)
    }
}

private struct ChatNoticeSurface: ViewModifier {
    @Environment(\.hudInk) private var hud

    func body(content: Content) -> some View {
        if hud {
            content.hudGlass(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous))
        } else {
            content.shellCard()
        }
    }
}

extension View {
    func chatNotice() -> some View {
        modifier(ChatNoticeSurface())
    }
}
