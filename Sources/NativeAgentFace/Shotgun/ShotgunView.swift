import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `ShotgunView.swift` | `ShotgunView`: driving-session transcript/composer, live step and Stop/Resume/Watch controls through existing owners |

struct ShotgunView: View {
    static let radius = ShellRadius.pane

    let onSize: (CGSize) -> Void

    @Environment(AppModel.self) private var appModel
    @State private var watching = false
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
        .faceStage(\.chatStage, shown: isShown)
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
        VStack(alignment: .leading, spacing: NativeAgentShellLayout.plateGap) {
            ShotgunHeader(sessionId: sessionId, isShown: isShown, watching: $watching)
            if watching {
                ShotgunPreview(sessionId: sessionId)
            }
            if isShown {
                VStack(alignment: .leading, spacing: 0) {
                    TranscriptDocumentView(sessionID: sessionId, presentation: "shotgun")
                        .environment(\.transcriptOpenSettings) { [inlineCards] in inlineCards.openPage(.settings) }
                        .frame(maxHeight: .infinity)
                    ChatTurnStepsFace(sessionID: sessionId, horizontalInset: 0, topInset: NativeAgentSpacing.sm, bottomInset: 0)
                        .id(sessionId)
                }
            }
            ShotgunComposer(sessionId: sessionId, running: running, notice: $notice)
        }
        .padding(NativeAgentShellLayout.plateInsets.leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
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
            HStack(spacing: NativeAgentShellLayout.plateGap) {
                ShotgunWordButton(title: appModel.agentDisplayName, emphasis: true) { ShotgunController.shared.unfold() }
                    .help("Open Shotgun")
                ShotgunCloseButton()
            }
            .padding(.horizontal, NativeAgentShellLayout.plateInsets.leading)
            .padding(.vertical, NativeAgentSpacing.sm)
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
        ShotgunWordButton(title: "Close") { ShotgunController.shared.close() }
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
            if emphasis {
                Text(title).foregroundStyle(ShellInk.text)
            } else {
                Text(title)
            }
        }
        .buttonStyle(.shellPlain)
        .font(emphasis ? ShellType.labelSemibold : ShellType.label)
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
            return HeaderState(
                hasTurn: true, running: turn.isRunning, phase: turn.phase,
                line: TurnStepLine.line(turn), previewShowable: turn.preview?.isShowable == true
            )
        }
        HStack(spacing: NativeAgentShellLayout.plateGap) {
            if state.running {
                TurnStepLine(sessionId: sessionId, line: state.line, animates: isShown)
            } else if let phase = state.phase {
                Text(ShotgunView.endWord(phase))
                    .font(ShellType.labelSemibold)
                    .foregroundStyle(ShellInk.text)
                Text("·")
                    .font(ShellType.label)
                    .foregroundStyle(ShellInk.faint)
                    .accessibilityHidden(true)
                ShotgunWordButton(title: "Open") { ShotgunController.shared.expand() }
                    .help("Open NativeAgent")
            } else {
                Text(appModel.agentDisplayName)
                    .font(ShellType.labelSemibold)
                    .foregroundStyle(ShellInk.quiet)
            }
            Spacer(minLength: NativeAgentSpacing.xs)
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
                ShotgunWordButton(title: "Open") { ShotgunController.shared.expand() }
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

struct TurnStepLine: View {
    let sessionId: String
    let line: String
    let animates: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var step: String { line.components(separatedBy: " · ").first ?? line }

    private var swap: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                              removal: .move(edge: .top).combined(with: .opacity))
    }

    var body: some View {
        AgentMarkAlive(session: sessionId, animates: animates)
            .frame(width: 12, height: 12)
        ZStack(alignment: .leading) {
            Text(line)
                .font(ShellType.label)
                .foregroundStyle(ShellInk.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(step)
                .transition(swap)
        }
        .clipped()
        .animation(NativeAgentMotion.crossfade, value: step)
        .help(line)
    }

    nonisolated static func line(_ turn: TurnFace) -> String {
        let preview = turn.preview
        if turn.phase == .waiting || turn.phase == .retrying { return turn.card?.detail ?? "Waiting" }
        let doing = preview?.imageError ?? (preview?.isShowable == true ? preview?.caption ?? "" : turn.liveLine ?? "Working")
        return turn.answering.map { doing + " · " + $0 } ?? doing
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
                .clipShape(RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous)
                        .strokeBorder(NativeAgentShell.hairline, lineWidth: 0.5)
                )
                .accessibilityLabel("What I am looking at: \(preview.caption)")
        }
    }
}

private struct ShotgunComposer: View {
    let sessionId: String
    let running: Bool
    @Binding var notice: String?

    @Environment(AppModel.self) private var appModel
    @FocusState private var composerFocused: Bool
    @State private var voiceOwner = UUID()

    var body: some View {
        let draft = appModel.composerDraft(for: sessionId)
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = appModel.chatPendingAttachments[sessionId] ?? []
        let shownTurn = appModel.turnPart("turnID", for: sessionId) { $0?.turnID }
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            MacChatOtherSessionsBanner(sessionID: sessionId)
            HStack(alignment: .bottom, spacing: NativeAgentSpacing.sm) {
                TextField("Message me…", text: draft.textBinding, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(ShellType.body)
                    .lineLimit(1...4)
                    .focused($composerFocused)
                    .onSubmit { send() }
                ShotgunSendButton(
                    canSend: running ? draft.hasVisibleText : canSend(text, attachments: attachments),
                    running: running,
                    onStop: { appModel.stopTurn(shownTurn, in: sessionId) },
                    onSend: { send() }
                )
            }
            .padding(.horizontal, NativeAgentSpacing.md)
            .padding(.vertical, NativeAgentSpacing.sm)
            .background(
                NativeAgentShell.softFill,
                in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous)
            )
            if let notice {
                Text(notice)
                    .font(ShellType.caption)
                    .foregroundStyle(ShellInk.quiet)
                    .lineLimit(2)
                    .onChange(of: draft.text) { _, _ in self.notice = nil }
            }
        }
        .onDisappear { draft.endDictation(owner: voiceOwner) }
        .onChange(of: sessionId) { previous, _ in
            appModel.chatComposerDrafts[previous]?.endDictation(owner: voiceOwner)
        }
    }

    private func canSend(_ text: String, attachments: [FaceAttachment]) -> Bool {
        !text.isEmpty || !attachments.isEmpty
    }

    private func send() {
        let draft = appModel.composerDraft(for: sessionId)
        if draft.settleDictation(owner: voiceOwner, model: appModel, toast: { notice = $0 }, then: {
            if ShotgunController.shared.selectedSessionID == sessionId { send() }
        }) { return }
        let submitted = appModel.readFaceComposer(session: sessionId)
        let text = submitted.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend(text, attachments: submitted.attachments) else { return }
        let session = sessionId
        appModel.sendComposer(submitted, text: text) { message in
            if ShotgunController.shared.selectedSessionID == session { notice = message }
        }
        if ShotgunController.shared.selectedSessionID == session { ShotgunController.shared.giveKeyboardBack() }
    }
}

private struct ShotgunSendButton: View {
    let canSend: Bool
    let running: Bool
    let onStop: () -> Void
    let onSend: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let lit = running || canSend
        let stops = running && !canSend
        Button {
            if stops { onStop() }
            else { onSend() }
        } label: {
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
            .animation(Animation.respecting(NativeAgentMotion.arrivalCurve, reduceMotion: reduceMotion), value: stops)
            .frame(width: 36, height: 36)
            .background(lit ? NativeAgentShell.pressedFill : NativeAgentShell.quietFill, in: Circle())
            .foregroundStyle(lit ? ShellInk.text : ShellInk.faint)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!lit)
        .help(stops ? "Stop what I am doing" : running ? "Send into what I am doing; I take it at my next step" : "Send")
        .accessibilityLabel(stops ? "Stop" : running ? "Send into reply in progress" : "Send")
        .contextMenu {
            if running, canSend { Button("Stop what I am doing", action: onStop) }
        }
    }

    private var glyphSwap: AnyTransition {
        reduceMotion ? .identity : .scale(scale: 0.5).combined(with: .opacity)
    }
}
