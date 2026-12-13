import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatComposerChrome.swift` | `ComposerKeys`: editor-scoped Tab, slash, Shift-Return and attachment paste interception; shared composer chrome |

struct ComposerKeys: NSViewRepresentable {
    var active: Bool
    var move: (Bool) -> Bool
    var suggestionKey: ((UInt16) -> Bool)? = nil
    var onPaste: (([NSItemProvider]) -> Void)? = nil

    func makeNSView(context: Context) -> TabView { TabView() }
    func updateNSView(_ view: TabView, context: Context) {
        view.active = active
        view.move = move
        view.suggestionKey = suggestionKey
        view.onPaste = onPaste
    }

    static func dismantleNSView(_ view: TabView, coordinator: ()) { view.stop() }

    final class TabView: NSView {
        var active = false
        var move: ((Bool) -> Bool)?
        var suggestionKey: ((UInt16) -> Bool)?
        var onPaste: (([NSItemProvider]) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, active, !isHiddenOrHasHiddenAncestor, event.window === window,
                      let editor = window?.firstResponder as? NSTextView else { return event }
                if let onPaste,
                   event.charactersIgnoringModifiers?.lowercased() == "v",
                   event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
                    let providers = ChatAttachmentTypeResolver.clipboardAttachmentProviders()
                    guard !providers.isEmpty else { return event }
                    onPaste(providers)
                    return nil
                }
                guard !event.modifierFlags.contains(.command),
                      !event.modifierFlags.contains(.control) else { return event }
                if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                   !editor.hasMarkedText(), suggestionKey?(event.keyCode) == true {
                    return nil
                }
                if (event.keyCode == 36 || event.keyCode == 76),
                   event.modifierFlags.contains(.shift),
                   !event.modifierFlags.contains(.option),
                   !editor.hasMarkedText() {
                    editor.insertText("\n", replacementRange: editor.selectedRange())
                    return nil
                }
                guard event.keyCode == 48 else { return event }
                if event.modifierFlags.contains(.option) {
                    editor.insertText("\t", replacementRange: editor.selectedRange())
                } else if move?(event.modifierFlags.contains(.shift)) != true {
                    if event.modifierFlags.contains(.shift) {
                        window?.selectPreviousKeyView(editor)
                    } else {
                        window?.selectNextKeyView(editor)
                    }
                }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
struct AttachmentChip: View {
    var attachment: FaceAttachment
    var failure: String? = nil
    var onRemove: () -> Void

    var body: some View {
        HStack(spacing: NativeAgentSpacing.xs) {
            Image(systemName: attachment.mimeType.hasPrefix("image/") ? "photo" : "doc")
                .font(ShellType.caption)
            Text(attachment.name)
                .font(ShellType.caption)
                .lineLimit(1)
            if let failure {
                Text(failure)
                    .font(ShellType.caption)
                    .foregroundStyle(NativeAgentShell.trouble)
                    .lineLimit(1)
            } else if attachment.isPreparing {
                Text("Preparing…")
                    .font(ShellType.caption)
                    .foregroundStyle(NativeAgentShell.secondary)
            } else if attachment.byteCount > 0 {
                Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file))
                    .font(ShellType.caption)
                    .foregroundStyle(NativeAgentShell.secondary)
            }
            ShellCloseGlyph(label: "Remove attachment") { onRemove() }
        }
        .padding(.horizontal, NativeAgentSpacing.sm)
        .padding(.vertical, NativeAgentSpacing.xs)
    }
}

struct ChatProviderConnectEmptyState: View {
    static let title = "Connect an AI provider to start chatting"
    static let detail = "Sign in with an account you already use, or open Providers to add an API key or repair a connection."
    static let actionTitle = "Open Providers"

    let needsConnection: Bool
    var onConnect: () -> Void

    var body: some View {
        VStack(spacing: NativeAgentSpacing.xl) {
            if needsConnection {
                NativeEmptyState(title: Self.title, detail: Self.detail)
            }
            OAuthSignInButton.accountButtons(offered: needsConnection)
            if needsConnection {
                Button(Self.actionTitle, action: onConnect)
                    .buttonStyle(.shellPlain)
                    .font(ShellType.labelMedium)
                    .accessibilityIdentifier("chat.empty-state.connect-provider")
            }
        }
        .modifier(FaceObservation(demand: needsConnection ? .key(.settings) : nil))
    }
}

enum ChatSessionListEmptyStatePresentation {
    static func message(totalSessionCount: Int, searchQuery: String) -> String {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if totalSessionCount == 0 && query.isEmpty {
            return "No conversations yet"
        }
        return "No matching conversations"
    }
}

enum ChatEmptyStateSuggestionAction {
    @MainActor
    static func apply(
        _ suggestion: String,
        model: AppModel,
        activeSessionID: String
    ) {
        guard !activeSessionID.isEmpty else { return }
        model.composerDraft(for: activeSessionID).edit(suggestion)
    }
}

enum ChatComposerSendAction: Equatable {
    case send
    case steer

    static func resolve(isRunning: Bool) -> Self {
        isRunning ? .steer : .send
    }

    var label: String {
        switch self {
        case .send: return "Send message"
        case .steer: return "Send into reply in progress"
        }
    }

    var hint: String {
        switch self {
        case .send: return "Start a response in this conversation"
        case .steer: return "The reply in progress takes this at its next step"
        }
    }
}

#if DEBUG
func composerCardRequestedForCapture() -> ChatComposerCard? {
    switch ProcessInfo.processInfo.environment["COMPOSER_CARD_OPEN"] {
    case "context": .context
    case "model": .model
    case "effort": .effort
    case "trust": .trust
    default: nil
    }
}
#endif

struct MacChatComposerControlStrip<InputContent: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead

    @Environment(ComposerShellState.self) private var composerCardState: ComposerShellState?

    let isListening: Bool
    let isStopping: Bool
    let screenCaptureAllowed: Bool
    let screenCaptureDisabled: Bool
    let pendingAttachmentCount: Int
    let isRunning: Bool
    let canSend: () -> Bool
    let onToggleVoice: () -> Void
    let onDiscardVoice: () -> Void
    let onCaptureScreen: () -> Void
    let onAttach: () -> Void
    let onStop: () -> Void
    let onSend: () -> Void
    var onFocusRequest: (() -> Void)?
    var isFocused: Bool = false
    var sessionId: String? = nil
    var showsConversationSettings: Bool = false
    var focusWordToken: Int = 0
    let inputContent: InputContent

    init(
        isListening: Bool,
        isStopping: Bool,
        screenCaptureAllowed: Bool,
        screenCaptureDisabled: Bool,
        pendingAttachmentCount: Int,
        isRunning: Bool,
        canSend: @escaping () -> Bool,
        onToggleVoice: @escaping () -> Void,
        onDiscardVoice: @escaping () -> Void,
        onCaptureScreen: @escaping () -> Void,
        onAttach: @escaping () -> Void,
        onStop: @escaping () -> Void,
        onSend: @escaping () -> Void,
        onFocusRequest: (() -> Void)? = nil,
        isFocused: Bool = false,
        sessionId: String? = nil,
        showsConversationSettings: Bool = false,
        focusWordToken: Int = 0,
        @ViewBuilder inputContent: () -> InputContent
    ) {
        self.isListening = isListening
        self.isStopping = isStopping
        self.screenCaptureAllowed = screenCaptureAllowed
        self.screenCaptureDisabled = screenCaptureDisabled
        self.pendingAttachmentCount = pendingAttachmentCount
        self.isRunning = isRunning
        self.canSend = canSend
        self.onToggleVoice = onToggleVoice
        self.onDiscardVoice = onDiscardVoice
        self.onCaptureScreen = onCaptureScreen
        self.onAttach = onAttach
        self.onStop = onStop
        self.onSend = onSend
        self.onFocusRequest = onFocusRequest
        self.isFocused = isFocused
        self.sessionId = sessionId
        self.showsConversationSettings = showsConversationSettings
        self.focusWordToken = focusWordToken
        self.inputContent = inputContent()
    }

    private var optionsAccessibilityLabel: String {
        var parts = ["Message options"]
        if isListening { parts.append("voice input active") }
        if pendingAttachmentCount > 0 {
            parts.append("\(pendingAttachmentCount) attachment\(pendingAttachmentCount == 1 ? "" : "s")")
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentShellLayout.plateGap) {
            inputContent
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: NativeAgentSpacing.xs) {
                Menu {
                    Button {
                        if screenCaptureAllowed { onCaptureScreen() }
                        else { SettingsLink.open(.trust) }
                    } label: {
                        Label(
                            screenCaptureAllowed ? "Show my screen" : "Enable screen capture in Trust",
                            systemImage: "camera.viewfinder"
                        )
                    }
                    .disabled(screenCaptureAllowed && screenCaptureDisabled)
                    Button(action: onAttach) {
                        Label("Attach an image or file…", systemImage: "paperclip")
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "plus")
                            .font(ShellType.bodyMedium)
                            .foregroundStyle(NativeAgentShell.secondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                        if pendingAttachmentCount > 0 {
                            Text("\(pendingAttachmentCount)")
                                .font(ShellType.captionMedium)
                                .foregroundStyle(NativeAgentShell.room)
                                .contentTransition(reduceMotion ? .identity : .numericText(value: Double(pendingAttachmentCount)))
                                .animation(
                                    Animation.respecting(NativeAgentMotion.quick, reduceMotion: reduceMotion),
                                    value: pendingAttachmentCount
                                )
                                .padding(3)
                                .background(NativeAgentShell.text, in: Circle())
                                .offset(x: 4, y: -2)
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Screen capture and attachments")
                .accessibilityLabel(optionsAccessibilityLabel)
                .ownControl(.attach)

                Button(action: onToggleVoice) {
                    if isListening {
                        Image(systemName: "mic.fill")
                            .font(ShellType.bodyMedium)
                            .foregroundStyle(NativeAgentShell.text)
                            .frame(width: 32, height: 32)
                    } else {
                        Image(systemName: "mic")
                            .font(ShellType.bodyMedium)
                            .frame(width: 32, height: 32)
                    }
                }
                .buttonStyle(.shellGlyph)
                .help(isListening ? "Stop listening" : "Voice input")
                .accessibilityLabel(isListening ? "Stop listening" : "Voice input")
                .disabled(isStopping)
                .ownControl(.voice)

                if isListening || isStopping {
                    if isStopping {
                        Text("Waiting for transcript")
                            .font(ShellType.label)
                            .foregroundStyle(NativeAgentShell.secondary)
                    }
                    Button(action: onDiscardVoice) {
                        Image(systemName: "xmark")
                            .font(ShellType.bodyMedium)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.shellGlyph)
                    .help("Discard voice input")
                    .accessibilityLabel("Discard voice input")
                }

                if showsConversationSettings {
                    ChatComposerSettings(focusWordToken: focusWordToken)
                } else {
                    Spacer(minLength: 0)
                }

                MacChatComposerSendButton(isRunning: isRunning, canSend: canSend, onStop: onStop, onSend: onSend)
            }
            .pointerStyle(.default)
        }
        .padding(.horizontal, NativeAgentShellLayout.roomGutter)
        .padding(.vertical, NativeAgentSpacing.md)
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    composerCardState?.dismiss()
                    onFocusRequest?()
                }
                .pointerStyle(.default)
            if reduceTransparency || quietOffscreenRead {
                RoundedRectangle(
                    cornerRadius: NativeAgentShellLayout.composerRadius,
                    style: .continuous
                )
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay {
                    RoundedRectangle(
                        cornerRadius: NativeAgentShellLayout.composerRadius,
                        style: .continuous
                    )
                    .strokeBorder(NativeAgentShell.hairline, lineWidth: 1)
                }
            }
            HazeBottomGlow(cornerRadius: NativeAgentShellLayout.composerRadius)
            ThinkingGlow(kind: .shimmer, cornerRadius: NativeAgentShellLayout.composerRadius, sessionId: sessionId)
        }
        .glassEffect(
            reduceTransparency || quietOffscreenRead ? .identity : HouseGlass.plate,
            in: RoundedRectangle(
                cornerRadius: NativeAgentShellLayout.composerRadius,
                style: .continuous
            )
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: NativeAgentShellLayout.composerRadius,
                style: .continuous
            )
            .strokeBorder(NativeAgentShell.text, lineWidth: isFocused ? 2 : 0)
            .animation(reduceMotion ? nil : NativeAgentMotion.quick, value: isFocused)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay { ThinkingGlow(kind: .rim, cornerRadius: NativeAgentShellLayout.composerRadius, sessionId: sessionId) }
        #if DEBUG
        .onAppear {
            if showsConversationSettings, let card = composerCardRequestedForCapture(),
               let state = composerCardState {
                state.open(card)
            }
        }
        #endif
        .onChange(of: isFocused) { _, focused in
            if focused { composerCardState?.dismiss() }
        }
        .onChange(of: isRunning) { _, running in
            if running { composerCardState?.dismiss() }
        }
    }

}

private struct MacChatComposerSendButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isRunning: Bool
    let canSend: () -> Bool
    let onStop: () -> Void
    let onSend: () -> Void

    private var sendAction: ChatComposerSendAction { .resolve(isRunning: isRunning) }

    private var glyphSwap: AnyTransition {
        reduceMotion ? .identity : .scale(scale: 0.5).combined(with: .opacity)
    }

    var body: some View {
        let canSend = self.canSend()
        let lit = isRunning || canSend
        let stops = isRunning && !canSend
        Button(action: stops ? onStop : onSend) {
            ZStack {
                if stops {
                    Image(systemName: "stop.fill")
                        .font(ShellType.label)
                        .transition(glyphSwap)
                } else {
                    Image(systemName: "arrow.right")
                        .font(ShellType.body)
                        .transition(glyphSwap)
                }
            }
            .animation(
                Animation.respecting(NativeAgentMotion.quick, reduceMotion: reduceMotion),
                value: [stops, lit]
            )
            .frame(width: 36, height: 36)
            .background(lit ? NativeAgentShell.pressedFill : NativeAgentShell.quietFill, in: Circle())
            .foregroundStyle(lit ? NativeAgentShell.text : NativeAgentShell.tertiary)
        }
        .buttonStyle(.shellGlyph)
        .shellKeyboardTarget(.send)
        .disabled(!lit)
        .animation(
            Animation.respecting(NativeAgentMotion.quick, reduceMotion: reduceMotion),
            value: lit
        )
        .help(stops ? "Stop generation" : "\(sendAction.label). \(sendAction.hint)")
        .accessibilityLabel(stops ? "Stop generation" : sendAction.label)
        .accessibilityHint(stops ? "" : sendAction.hint)
        .ownControl(stops ? OwnControlName.stop : .send)
        .contextMenu {
            if isRunning, canSend { Button("Stop generation", action: onStop) }
        }
    }
}

struct ChatComposerTray: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Namespace private var glass

    let attachments: [FaceAttachment]
    let onRemoveAttachment: (String) -> Void
    let onGoTo: (String) -> Void

    static let gap: CGFloat = 6
    static let radius = ShellRadius.plate

    private struct Contents: Equatable {
        var attachments: [String]
        var hasOthers: Bool
        var isEmpty: Bool {
            attachments.isEmpty && !hasOthers
        }
    }

    private var contents: Contents {
        let activeSession = appModel.activeChatSessionId
        let hasOthers = appModel.face.slot(.turns).select("composerTray.hasOthers:\(activeSession)", as: TurnSessionsFace.self) { face in
            face?.movements?.contains { $0.identity.sessionId != activeSession } == true
        }
        return Contents(
            attachments: attachments.map(\.id),
            hasOthers: hasOthers
        )
    }

    var body: some View {
        let contents = contents
        VStack(spacing: 0) {
            if !contents.isEmpty {
                rows(contents)
                    .padding(.horizontal, NativeAgentShellLayout.roomGutter)
                    .padding(.vertical, NativeAgentShellLayout.plateInsets.top)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        if reduceTransparency || quietOffscreenRead {
                            RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                                .overlay {
                                    RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                                        .strokeBorder(NativeAgentShell.hairline, lineWidth: 1)
                                }
                        }
                    }
                    .glassEffect(
                        reduceTransparency || quietOffscreenRead ? .identity : HouseGlass.plate,
                        in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    )
                    .glassEffectID("composer.tray", in: glass)
                    .glassEffectTransition(reduceMotion ? .identity : .materialize)
                    .transition(.opacity)
                    .padding(.bottom, Self.gap)
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.glide, reduceMotion: reduceMotion),
                   value: contents)
    }

    private func rows(_ contents: Contents) -> some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if !attachments.isEmpty {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: NativeAgentSpacing.sm) {
                            ForEach(attachments, id: \.id) { att in
                                AttachmentChip(attachment: att, failure: appModel.chatAttachmentFailures[att.id]) { onRemoveAttachment(att.id) }
                                    .transition(.opacity)
                            }
                        }
                    }
                    if attachments.count >= 2 {
                        Text("I'll treat these as one combined input.")
                            .font(ShellType.caption)
                            .foregroundStyle(NativeAgentShell.secondary)
                    }
                }
                .transition(.opacity)
            }
            if contents.hasOthers {
                MacChatOtherSessionsBanner(
                    sessionID: appModel.activeChatSessionId,
                    onGoTo: onGoTo
                )
            }
        }
    }
}
