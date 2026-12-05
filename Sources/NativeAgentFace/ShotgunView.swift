import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `ShotgunView.swift` | `ShotgunView`: driving-session transcript/composer, live step and Stop/Resume/Watch controls through existing owners |

/// Keep transcript, composer and Stop on the same driving session so remote turns stay controllable.
struct ShotgunView: View {
    static let radius: CGFloat = 22

    let onSize: (CGSize) -> Void

    @Environment(AppModel.self) private var appModel
    @State private var watching = false
    @State private var sending = false
    @State private var notice: String?
    private var inlineCards: CardControls { CardControls.shared }

    var body: some View {
        let controller = ShotgunController.shared
        let isShown = controller.isShown
        let sessionId = controller.selectedSessionID ?? appModel.activeChatSessionId
        let running = appModel.turnPart("shotgun.running", for: sessionId) { $0?.isRunning == true }
        let isTerminal = appModel.turnPart("shotgun.terminal", for: sessionId) { $0?.phase?.isTerminal == true }
        let waiting = appModel.face.slot(.conversation(session: sessionId)).select("waitingForPerson", as: ConversationFace.self) {
            $0?.waitingForPerson
        }
        let done = !running && waiting == false && isTerminal
        let isCollapsed = controller.collapsed && !running && waiting == false
        Group {
            if isCollapsed {
                pill
            } else {
                full(sessionId: sessionId, running: running, isShown: isShown)
            }
        }
        .environment(\.chatPageIsVisible, isShown)
        .preferredColorScheme(AppearanceController.shared.colorScheme)
        .onChange(of: done && isShown, initial: true) { _, now in controller.setDone(now) }
        .onChange(of: sessionId) { _, _ in notice = nil }
        .inlineCardSetup(inlineCards, sessionID: sessionId, active: isShown)
        .modifier(FaceObservation(demand: sessionId.isEmpty ? nil : .key(.conversation(session: sessionId))))
        .modifier(FaceObservation(demand: isShown ? .key(.macControl) : nil))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shotgun")
        .accessibilityIdentifier("shotgun")
    }

    private func full(sessionId: String, running: Bool, isShown: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ShotgunHeader(sessionId: sessionId, isShown: isShown, watching: $watching)
            if watching {
                ShotgunPreview(sessionId: sessionId)
            }
            if isShown {
                VStack(alignment: .leading, spacing: 0) {
                    TranscriptDocumentView(sessionID: sessionId, presentation: "shotgun")
                        .environment(\.transcriptOpenSettings) { [inlineCards] in inlineCards.openPage(.settings) }
                        .frame(maxHeight: .infinity)
                    ChatTurnStepsFace(sessionID: sessionId, showsStatus: false, horizontalInset: 0, topInset: 8, bottomInset: 0)
                        .id(sessionId)
                }
            }
            ShotgunComposer(sessionId: sessionId, running: running, sending: $sending, notice: $notice)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Exclude controls and transcript so dragging cannot steal their interactions.
            Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture())
        }
        .background {
            ThinkingGlow(kind: .shimmer, cornerRadius: Self.radius, sessionId: sessionId, wholeTurn: true)
        }
        .background { ShellSheet() }
        .clipShape(ConcentricRectangle())
        .ignoresSafeArea()
    }

    private var pill: some View {
        HouseGlassContainer(spacing: 0) {
            HStack(spacing: 10) {
                ShotgunWordButton(title: appModel.agentDisplayName, emphasis: true) { ShotgunController.shared.unfold() }
                    .help("Open Shotgun")
                ShotgunCloseButton()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .fixedSize()
            .houseSurface(in: Capsule(), opaqueFill: NativeAgentShell.room)
            .gesture(WindowDragGesture())
            .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
    }

    static func endWord(_ phase: TurnPresentationPhase) -> String {
        switch phase {
        case .canceled: "Stopped"
        case .failed: "Couldn't finish"
        case .outcomeUnknown: "Outcome unknown"
        case .waitingOnPerson: "I'm waiting on you"
        default: "Done"
        }
    }
}

private struct ShotgunCloseButton: View {
    var body: some View {
        Button { ShotgunController.shared.close() } label: {
            Image(systemName: "xmark")
                .font(ShellType.caption)
                .foregroundStyle(NativeAgentShell.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Close Shotgun")
        .accessibilityLabel("Close Shotgun")
    }
}

private struct ShotgunWordButton: View {
    let title: String
    var emphasis = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(emphasis ? ShellType.labelSemibold : ShellType.label)
        .foregroundStyle(emphasis ? NativeAgentShell.text : NativeAgentShell.secondary)
    }
}


private struct ShotgunHeader: View {
    let sessionId: String
    let isShown: Bool
    @Binding var watching: Bool
    @Environment(AppModel.self) private var appModel

    private struct HeaderState: Equatable {
        let hasTurn: Bool
        let running: Bool
        let phase: TurnPresentationPhase?
        let line: String
        let previewShowable: Bool
    }

    var body: some View {
        let state = appModel.turnPart("shotgun.header", for: sessionId) { turn -> HeaderState in
            guard let turn else {
                return HeaderState(hasTurn: false, running: false, phase: nil, line: "", previewShowable: false)
            }
            let preview = turn.preview
            let line = (turn.phase == .waiting || turn.phase == .retrying) ? turn.card?.detail ?? "Waiting"
                : preview?.imageError ?? (preview?.isShowable == true ? preview?.caption ?? "" : turn.liveLine ?? "Working")
            return HeaderState(
                hasTurn: true, running: turn.isRunning, phase: turn.phase,
                line: line, previewShowable: preview?.isShowable == true
            )
        }
        HStack(spacing: 10) {
            if state.running {
                PulsingDot(color: NativeAgentShell.secondary, size: 7, animates: isShown)
                    .frame(width: 12)
                Text(state.line)
                    .font(ShellType.label)
                    .foregroundStyle(NativeAgentShell.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(state.line)
            } else if let phase = state.phase {
                Text(ShotgunView.endWord(phase))
                    .font(ShellType.labelSemibold)
                    .foregroundStyle(NativeAgentShell.text)
                Text("·")
                    .font(ShellType.label)
                    .foregroundStyle(NativeAgentShell.tertiary)
                    .accessibilityHidden(true)
                ShotgunWordButton(title: "Open") { ShotgunController.shared.expand() }
                    .help("Open NativeAgent")
            } else {
                Text(appModel.agentDisplayName)
                    .font(ShellType.labelSemibold)
                    .foregroundStyle(NativeAgentShell.secondary)
            }
            Spacer(minLength: 4)
            // The refusal can finish its turn before the user hands the Mac back.
            if ShotgunController.shared.driverAllowed == false,
               ShotgunController.shared.selectedSessionID != nil {
                ShotgunWordButton(title: "Resume", emphasis: true) { ShotgunController.shared.resume() }
                    .help("Hand the Mac back and ask me to continue")
            }
            if state.running {
                if state.previewShowable {
                    ShotgunWordButton(title: watching ? "Hide" : "Watch") { watching.toggle() }
                        .help(watching ? "Hide what I am looking at" : "Watch what I am looking at")
                }
                ShotgunWordButton(title: "Expand") { ShotgunController.shared.expand() }
                    .help("Open NativeAgent")
            } else if !state.hasTurn {
                ShotgunWordButton(title: "Open") { ShotgunController.shared.expand() }
                    .help("Open NativeAgent")
                ShotgunCloseButton()
            } else {
                ShotgunCloseButton()
            }
        }
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }
}

private struct ShotgunPreview: View {
    let sessionId: String
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let preview = appModel.turnPart("shotgun.preview", for: sessionId) { $0?.preview }
        if let preview, preview.isShowable, let image = preview.imageData {
            TurnPreviewImage(data: image, caption: preview.caption)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: 220)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(NativeAgentShell.hairline, lineWidth: 0.5)
                )
                .accessibilityLabel("What I am looking at: \(preview.caption)")
        }
    }
}

private struct ShotgunComposer: View {
    let sessionId: String
    let running: Bool
    @Binding var sending: Bool
    @Binding var notice: String?

    @Environment(AppModel.self) private var appModel
    @FocusState private var composerFocused: Bool

    var body: some View {
        let draft = appModel.composerDraft(for: sessionId)
        VStack(alignment: .leading, spacing: 4) {
            MacChatOtherSessionsBanner(sessionID: sessionId)
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message \(appModel.agentDisplayName)…", text: draft.textBinding, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(ShellType.body)
                    .lineLimit(1...4)
                    .focused($composerFocused)
                    .onSubmit { send() }
                ShotgunSendButton(
                    draft: draft,
                    running: running,
                    sending: sending,
                    onStop: { appModel.stopChatStream(sessionId: sessionId) },
                    onSend: { send() }
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                NativeAgentShell.softFill,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            if let notice {
                Text(notice)
                    .font(ShellType.caption)
                    .foregroundStyle(NativeAgentShell.secondary)
                    .lineLimit(2)
                    .onChange(of: draft.text) { _, _ in self.notice = nil }
            }
        }
    }

    private func send() {
        let draft = appModel.composerDraft(for: sessionId)
        let submitted = draft.text
        let editedAt = draft.editedAt
        let text = submitted.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = appModel.chatPendingAttachments[sessionId] ?? []
        guard !text.isEmpty || !attachments.isEmpty, !sending else { return }
        sending = true
        Task { @MainActor in
            defer { sending = false }
            switch await appModel.startChatTurnForSession(text, attachments: attachments, sessionId: sessionId) {
            case .accepted:
                let unchanged = draft.text == submitted && draft.editedAt == editedAt
                appModel.clearChatDraftAfterSend(submitted, sessionId: sessionId, editedAt: editedAt)
                if appModel.chatPendingAttachments[sessionId] == attachments { appModel.chatPendingAttachments[sessionId] = [] }
                if ShotgunController.shared.selectedSessionID == sessionId, unchanged {
                    ShotgunController.shared.giveKeyboardBack()
                }
            case .rejected(let message):
                if ShotgunController.shared.selectedSessionID == sessionId { notice = message }
            }
        }
    }
}

private struct ShotgunSendButton: View {
    let draft: ChatComposerDraft
    let running: Bool
    let sending: Bool
    let onStop: () -> Void
    let onSend: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let canSend = draft.hasVisibleText && !sending
        let lit = running || canSend
        Button {
            if running { onStop() }
            else { onSend() }
        } label: {
            ZStack {
                if running {
                    Image(systemName: "stop.fill")
                        .font(ShellType.label)
                        .transition(glyphSwap)
                } else {
                    Image(systemName: "arrow.right")
                        .font(ShellType.body)
                        .transition(glyphSwap)
                }
            }
            .animation(Animation.respecting(NativeAgentMotion.arrivalCurve, reduceMotion: reduceMotion), value: running)
            .frame(width: 36, height: 36)
            .background(lit ? Color.primary.opacity(0.12) : NativeAgentShell.quietFill, in: Circle())
            .foregroundStyle(lit ? NativeAgentShell.text : NativeAgentShell.tertiary)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!lit)
        .help(running ? "Stop what I am doing" : "Send")
        .accessibilityLabel(running ? "Stop" : "Send")
        .contextMenu {
            if running {
                Button("Send into reply in progress", action: onSend)
                    .disabled(!canSend)
            }
        }
    }

    private var glyphSwap: AnyTransition {
        reduceMotion ? .identity : .scale(scale: 0.5).combined(with: .opacity)
    }
}
