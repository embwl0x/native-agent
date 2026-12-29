import AppKit
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `ChatComposerInput.swift` | `ChatComposerInput`: the composer of the main chat, the HUD's chat and a detached chat: the field with the files that go with it and what the user holds over it (`ComposerHand`, its height the box's growth), attachments, voice, chat settings, the way back to the newest words, Stop and Send on one plate and its foot under it |

struct ChatComposerActs {
    let toggleVoice: () -> Void
    let captureScreen: () -> Void
    let attach: () -> Void
    let send: () -> Void
    var suggestsCommands = false
    let transcript: TranscriptDocumentHandle
}

struct ChatComposerInput: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(ComposerShellState.self) private var cards: ComposerShellState?
    let draft: ChatComposerDraft
    let session: String
    var isActive = true
    var showsSettings = true
    @FocusState.Binding var inputFocused: Bool
    let acts: ChatComposerActs
    var onGoTo: ((String) -> Void)?
    var measured: ((_ resting: CGFloat, _ growth: CGFloat) -> Void)?

    @State private var focusWordToken = 0
    @State private var whole: CGFloat = 0
    @State private var field: CGFloat = 0
    @State private var oneLine: CGFloat = 0

    private struct Measure: Equatable {
        var resting: CGFloat
        var growth: CGFloat
    }

    private var measure: Measure? {
        guard measured != nil, whole > 0, field > 0, oneLine > 0 else { return nil }
        return Measure(resting: (whole - field + oneLine).rounded(), growth: max(0, field - oneLine).rounded())
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: NativeAgentShellLayout.composerRadius, style: .continuous) }

    private func readiness() -> ComposerReadiness { appModel.readiness(in: session) }

    var body: some View {
        let solid = reduceTransparency || quietOffscreenRead
        let stop = appModel.shownStop(in: session)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: NativeAgentShellLayout.plateGap) {
                ComposerHand(session: session, files: session, focused: inputFocused, goTo: { [transcript = acts.transcript] in transcript.goTo($0) }) {
                    ComposerField(
                        draft: draft, placeholder: ChatShellCopy.composerPlaceholder, active: isActive, focused: $inputFocused,
                        tabInto: showsSettings ? { backwards in
                            guard !backwards else { return false }
                            focusWordToken += 1
                            inputFocused = false
                            return true
                        } : nil,
                        suggestsCommands: acts.suggestsCommands, onSend: acts.send
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat?.self) { [measuring = measured != nil] in measuring ? $0.size.height : nil } action: {
                    if let height = $0 { field = height }
                }
                .background(alignment: .topLeading) {
                    if measured != nil {
                        Text(verbatim: ChatShellCopy.composerPlaceholder)
                            .transcriptFont()
                            .lineLimit(1)
                            .fixedSize(horizontal: false, vertical: true)
                            .hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { oneLine = $0 }
                    }
                }
                HStack(spacing: NativeAgentSpacing.xs) {
                    ComposerAttachMenu(session: session, isRunning: stop != nil, onCaptureScreen: acts.captureScreen, onAttach: acts.attach)
                    ComposerVoiceButton(draft: draft, onToggle: acts.toggleVoice)
                    if showsSettings { ChatComposerSettings(focusWordToken: focusWordToken) } else { Spacer(minLength: 0) }
                    ComposerLatest(transcript: acts.transcript, session: session)
                    ComposerSend(stop: stop, readiness: readiness, onSend: acts.send)
                }
                .pointerStyle(.default)
            }
            .padding(.horizontal, NativeAgentShellLayout.roomGutter)
            .padding(.vertical, NativeAgentSpacing.md)
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        cards?.dismiss()
                        inputFocused = true
                    }
                    .pointerStyle(.default)
                if solid {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                        .overlay { shape.strokeBorder(NativeAgentShell.hairline, lineWidth: 1) }
                }
                HazeBottomGlow(cornerRadius: NativeAgentShellLayout.composerRadius)
                ThinkingGlow(kind: .shimmer, cornerRadius: NativeAgentShellLayout.composerRadius, sessionId: session)
            }
            .glassEffect(solid ? .identity : HouseGlass.plate, in: shape)
            .shellFocusRing(shape, focused: inputFocused)
            .overlay { ThinkingGlow(kind: .rim, cornerRadius: NativeAgentShellLayout.composerRadius, sessionId: session) }
            ComposerFoot(draft: draft, readiness: readiness) { MacChatOtherSessionsBanner(sessionID: session, onGoTo: onGoTo) }
        }
        .onGeometryChange(for: CGFloat?.self) { [measuring = measured != nil] in measuring ? $0.size.height : nil } action: {
            if let height = $0 { whole = height }
        }
        .onChange(of: measure, initial: true) { _, now in if let now { measured?(now.resting, now.growth) } }
        .onAppear { cards?.session = session }
        .onChange(of: session) { _, session in cards?.session = session }
        .onDisappear { cards?.session = nil }
        .onChange(of: inputFocused) { _, focused in if focused { cards?.dismiss() } }
        .onChange(of: stop != nil) { _, running in if running { cards?.dismiss() } }
    }
}

private struct ComposerAttachMenu: View {
    @Environment(AppModel.self) private var appModel
    let session: String
    let isRunning: Bool
    let onCaptureScreen: () -> Void
    let onAttach: () -> Void

    var body: some View {
        let allowed = appModel.settingsScreenCaptureEnabled == true
        let count = appModel.chatPendingAttachments[session]?.count ?? 0
        HeldControlSize { Menu {
            Button {
                if allowed { onCaptureScreen() } else {
                    MacFaceLinks.show(.init(page: "trust", item: "trust.screen_capture", session: nil, message: nil))
                }
            } label: {
                Label(allowed ? "Show my screen" : "Enable screen capture in Trust", systemImage: "camera.viewfinder")
            }
            .disabled(allowed && (isRunning || appModel.capturing(in: session)))
            Button(action: onAttach) { Label("Attach a file or folder…", systemImage: "paperclip") }
        } label: {
            Image(systemName: "plus")
                .font(ShellType.bodyMedium)
                .foregroundStyle(ShellInk.quiet)
                .frame(width: NativeAgentShellLayout.glyphButtonSize, height: NativeAgentShellLayout.glyphButtonSize)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize() }
        .help("Screen capture and attachments")
        .accessibilityLabel(count == 0 ? "Message options" : "Message options, \(count) attachment\(count == 1 ? "" : "s")")
        .ownControl(.attach)
    }
}

private struct ComposerVoiceButton: View {
    let draft: ChatComposerDraft
    let onToggle: () -> Void

    var body: some View {
        let voice = draft.voiceInput
        let microphone = voice.microphone
        let listening = microphone == .listening
        Button(action: onToggle) { glyph(listening ? "mic.fill" : "mic", lit: listening) }
            .buttonStyle(.shellGlyph)
            .help(listening ? "Stop listening" : "Voice input")
            .accessibilityLabel(listening ? "Stop listening" : "Voice input")
            .disabled(!listening && microphone != .off)
            .ownControl(.voice)
        if microphone == .opening {
            Button("Cancel") { draft.endDictation(discard: true) }
                .buttonStyle(.shellPlain)
                .font(ShellType.label)
                .help("Stop opening the microphone")
        } else if voice.operation != nil {
            Button { draft.endDictation(discard: true) } label: { glyph("xmark", lit: false) }
                .buttonStyle(.shellGlyph)
                .help("Discard voice input")
                .accessibilityLabel("Discard voice input")
        }
        if let words = Self.words(microphone) {
            Text(words)
                .font(ShellType.label)
                .foregroundStyle(ShellInk.quiet)
                .lineLimit(1)
        }
    }

    private static func words(_ microphone: FaceVoiceInput.Microphone) -> String? {
        switch microphone {
        case .off, .listening: nil
        case .opening: "Opening the microphone…"
        case .closing: "Closing the microphone…"
        case .finishing: "Finishing your words…"
        }
    }

    @ViewBuilder
    private func glyph(_ name: String, lit: Bool) -> some View {
        let image = Image(systemName: name)
            .font(ShellType.bodyMedium)
            .frame(width: NativeAgentShellLayout.glyphButtonSize, height: NativeAgentShellLayout.glyphButtonSize)
        if lit { image.foregroundStyle(ShellInk.text) } else { image }
    }
}

enum ChatTranscriptPresentation {
    static func hasVisibleText(_ text: some StringProtocol) -> Bool {
        text.contains { !$0.isWhitespace }
    }
}
