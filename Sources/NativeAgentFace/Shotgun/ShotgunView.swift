import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `ShotgunView.swift` | `ShotgunView`: driving-session transcript/composer, live step and Stop/Resume/Watch controls through existing owners |

struct ShotgunView: View {
    static let radius = ShellRadius.pane

    let onSize: (CGSize) -> Void

    @Environment(AppModel.self) private var appModel
    @State private var watching = false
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
                full(sessionId: sessionId, isShown: isShown)
            }
        }
        .faceStage(\.chatStage, shown: isShown)
        .environment(\.layoutDirection, TranscriptDirection.layout)
        .preferredColorScheme(AppearanceController.shared.colorScheme)
        .onChange(of: done && isShown, initial: true) { _, now in controller.setDone(now) }
        .inlineCardSetup(inlineCards, sessionID: sessionId, active: isShown)
        .modifier(FaceObservation(demand: sessionId.isEmpty ? nil : .key(.conversation(session: sessionId))))
        .modifier(FaceObservation(demand: isShown ? .key(.macControl) : nil))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shotgun")
        .accessibilityIdentifier("shotgun")
    }

    private func full(sessionId: String, isShown: Bool) -> some View {
        VStack(alignment: .leading, spacing: NativeAgentShellLayout.plateGap) {
            ShotgunHeader(sessionId: sessionId, isShown: isShown, watching: $watching)
            if watching {
                ShotgunPreview(sessionId: sessionId)
            }
            if let place = appModel.chatPlaces[sessionId], let reason = place.refusal {
                ChatPlaceRefusal(session: sessionId, reason: reason, back: place.back)
                    .frame(maxHeight: .infinity)
            } else if isShown {
                VStack(alignment: .leading, spacing: 0) {
                    TranscriptDocumentView(sessionID: sessionId, presentation: "shotgun")
                        .environment(\.transcriptOpenSettings) { [inlineCards] in inlineCards.openPage(.settings) }
                        .frame(maxHeight: .infinity)
                    ChatTurnStepsFace(sessionID: sessionId, horizontalInset: 0, topInset: NativeAgentSpacing.sm, bottomInset: 0)
                        .id(sessionId)
                }
            }
            ShotgunComposer(sessionId: sessionId)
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
    @Environment(AppModel.self) private var appModel
    @FocusState private var composerFocused: Bool
    @State private var voiceOwner = UUID()

    var body: some View {
        let draft = appModel.composerDraft(for: sessionId)
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: NativeAgentSpacing.sm) {
                ComposerHand(session: sessionId, files: sessionId, focused: composerFocused) {
                    ComposerField(draft: draft, placeholder: ChatShellCopy.composerPlaceholder, lines: 1...4, focused: $composerFocused, onSend: send)
                }
                    .frame(maxWidth: .infinity, minHeight: NativeAgentShellLayout.sendButtonSize, alignment: .leading)
                ComposerSend(stop: appModel.shownStop(in: sessionId), readiness: readiness, onSend: send)
            }
            .padding(.horizontal, NativeAgentSpacing.md)
            .padding(.vertical, NativeAgentSpacing.sm)
            .background(
                NativeAgentShell.softFill,
                in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous)
            )
            ComposerFoot(draft: draft, readiness: readiness) { MacChatOtherSessionsBanner(sessionID: sessionId) }
        }
        .task(id: ShotgunController.shared.typing) {
            guard ShotgunController.shared.typing else { return }
            composerFocused = true
            ShotgunController.shared.typing = false
        }
        .onDisappear { draft.endDictation(owner: voiceOwner) }
        .onChange(of: sessionId) { previous, _ in
            appModel.chatComposerDrafts[previous]?.endDictation(owner: voiceOwner)
        }
    }

    private func readiness() -> ComposerReadiness { appModel.readiness(in: sessionId) }

    private func send() {
        let session = sessionId
        let isDriving: @MainActor () -> Bool = { ShotgunController.shared.selectedSessionID == session }
        appModel.submitComposer(in: session, owner: voiceOwner, literal: true, while: isDriving,
                                sent: { if isDriving() { ShotgunController.shared.giveKeyboardBack() } })
    }
}
