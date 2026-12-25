import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `ChatBoxView.swift` | The box as it is drawn and what stands above it: each part reads its own (the field its words, the keys what is running, the queue what waits), so nothing that lands elsewhere draws the field again; at accessibility text sizes a tall foot scrolls in the available room |

struct ChatFoot: View {
    let box: ChatBox
    let transcript: MobileTranscriptHandle

    @Environment(\.dynamicTypeSize) private var textSize
    @State private var height: CGFloat?
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 22

    var body: some View {
        if textSize.isAccessibilitySize {
            let room = max(line, transcript.roomHeight - line - NativeAgentMobileTheme.Spacing.md)
            ScrollView {
                foot.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .defaultScrollAnchor(box.isFocused ? .bottom : .top)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(height ?? room, room))
        } else { foot }
    }

    private var foot: some View {
        VStack(spacing: 0) {
            VStack(spacing: NativeAgentSpacing.sm) {
                ChatElsewhereLine()
                PhoneAskLine()
                WaitingCard(isTyping: box.isFocused, transcript: transcript)
                VoiceWords()
            }
            .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { transcript.endsAtFoot = $0 }
            .padding(.bottom, transcript.endsAtFoot ? NativeAgentSpacing.sm : 0)
            GlassEffectContainer(spacing: NativeAgentMobileTheme.Spacing.md) { ChatBoxView(box: box, transcript: transcript) }
        }
        .padding(.horizontal, NativeAgentMobileTheme.Spacing.lg)
        .padding(.bottom, NativeAgentMobileTheme.Spacing.sm)
    }
}

private struct ChatElsewhereLine: View {
    private let store = ChatStore.shared
    private let activity = PhoneTurnActivity.shared
    @Environment(PairedMacClient.self) private var client

    var body: some View {
        let movements = activity.display(for: client).elsewhere
        let pairing = store.currentPairing
        TurnElsewhereLine(
            movements: movements,
            open: { PhoneRoom.shared.notified = NotifiedChat(session: $0) },
            stop: { session in
                guard let first = movements.first, first.identity.sessionId == session,
                      let run = first.runID?.trimmedNonEmpty, !run.contains(",") else { return }
                Task {
                    guard let pairing, pairing == store.currentPairing else { return }
                    do { try await client.cancelChat(sessionID: session, runIDs: [run]) }
                    catch {
                        if pairing == store.currentPairing { store.errorBanner = "Not sure Stop worked: \(error.localizedDescription)" }
                    }
                }
            }
        )
    }
}

private struct ChatBoxView: View {
    @Bindable var box: ChatBox
    let transcript: MobileTranscriptHandle
    private let store = ChatStore.shared
    @Environment(PairedMacClient.self) private var client
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var minimumFieldWidth: CGFloat = 160

    var body: some View {
        let draft = box.draft, revision = draft.timesPut
        let send = { if box.draft === draft, draft.timesPut == revision, box.send(using: client) { transcript.goToLatest() } }
        let isLarge = dynamicTypeSize.isAccessibilitySize
        VStack(spacing: 8) {
            if let held = box.draft.inHand { MobileHeldLine(held: held) { if box.draft === draft { box.hold(nil) } } }
            if !box.photos.isEmpty || !box.files.isEmpty || box.isLoadingPhotos { ChatBoxAttachments(box: box) }
            ChatUnsentSpeech()
            ChatQueue(box: box)
            ComposerRows(canShareRow: draft.isEmpty && !isLarge, minimumFieldWidth: minimumFieldWidth) {
                MobileAttachmentMenu(box: box)
                    .accessibilitySortPriority(3)
                MobileChatComposerField(box: box, draft: box.draft, placeholder: placeholder, focused: $box.isFocused,
                                        room: isLarge ? transcript.roomHeight : nil,
                                        isSwitchingSession: store.isSwitchingSession, onSubmit: send)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilitySortPriority(2)
                HStack(spacing: 2) {
                    VoiceKey(box: box)
                    ChatSendKeys(box: box, send: send)
                }
                .accessibilitySortPriority(1)
            }
            .accessibilityElement(children: .contain)
        }
        .foregroundStyle(AlivePalette.text)
        .aliveTint()
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .aliveGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous), interactive: true)
        .overlay { PhoneThinkingLight() }
        .frame(maxWidth: NativeAgentSpacing.chatRoomWidth)
        .onChange(of: store.draftReloads) { box.reload() }
    }

    private var placeholder: String {
        let name = iCloudSyncEngine.shared.agentDisplayName
        return name == NativeAgentIdentity.displayName(nil) ? "Message…" : "Message \(name)…"
    }
}

private struct ChatSendKeys: View {
    let box: ChatBox
    let send: () -> Void
    private let store = ChatStore.shared
    @Environment(PairedMacClient.self) private var client
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isReplying = store.canStop || ChatSample.isStreaming
        let canSend = box.canSend
        let side = NativeAgentMobileTheme.Layout.controlHeight
        Button {
            guard !ChatSample.isOn else { return }
            store.stop(client: client)
        } label: {
            ZStack {
                if isReplying {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(AlivePalette.text)
                        .frame(width: 36, height: 36)
                        .background(AlivePalette.softFill, in: Circle())
                        .transition(NativeAgentMotion.pop(reduceMotion: reduceMotion))
                }
            }
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .animation(Animation.respecting(NativeAgentMotion.popCurve, reduceMotion: reduceMotion), value: isReplying)
        }
        .disabled(!isReplying)
        .accessibilityHidden(!isReplying)
        .accessibilityLabel("Stop generation")

        Button(action: send) {
            Image(systemName: "arrow.up")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(canSend ? AlivePalette.room : AlivePalette.secondary)
                .frame(width: 36, height: 36)
                .background(canSend ? AlivePalette.text : AlivePalette.softFill, in: Circle())
                .frame(width: side, height: side)
                .contentShape(Rectangle())
                .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: canSend)
        }
        .disabled(!canSend)
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityLabel("Send message")
    }
}

private struct ChatUnsentSpeech: View {
    private let store = ChatStore.shared
    @Environment(PairedMacClient.self) private var client

    var body: some View {
        ForEach(store.unsentSpeechForSelectedSession) { spoken in
            UnsentSpeechCard(spoken: spoken, isReady: !store.isSwitchingSession,
                             isElsewhere: store.belongsElsewhere(spoken),
                             edit: { store.editUnsentSpeech(spoken.id, text: $0) },
                             send: { store.sendUnsentSpeech(spoken.id, client: client, controls: .phone) },
                             discard: { store.discardUnsentSpeech(spoken.id) })
        }
    }
}

private struct ChatBoxAttachments: View {
    let box: ChatBox

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(box.files) { file in
                    HStack(spacing: 4) {
                        Label(file.name ?? "Document", systemImage: "doc")
                            .lineLimit(1)
                            .padding(.leading, 12)
                        Button { box.remove(file.id) } label: {
                            Image(systemName: "xmark.circle.fill")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove attached document")
                    }
                    .font(.footnote)
                    .background(AlivePalette.fill, in: Capsule())
                }
                if box.isLoadingPhotos {
                    Label("Loading photos", systemImage: "photo")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AlivePalette.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(AlivePalette.fill, in: Capsule())
                }
                ForEach(box.photos) { photo in
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: photo.thumbnail)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 58, height: 58)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(AlivePalette.hairline, lineWidth: NativeAgentMobileTheme.Layout.hairline)
                            }
                            .accessibilityLabel("Attached photo")
                        Button {
                            box.remove(photo.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.58))
                                .frame(width: 44, height: 44, alignment: .topTrailing)
                                .contentShape(Rectangle())
                        }
                        .padding(.trailing, -6).offset(y: -6)
                        .accessibilityLabel("Remove attached photo")
                    }
                    .accessibilityElement(children: .contain)
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

private struct ComposerRows: Layout {
    let canShareRow: Bool
    let minimumFieldWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(at: .zero, width: proposal.width, subviews: subviews)
            .reduce(CGRect.null) { $0.union($1) }.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(at: bounds.origin, width: bounds.width, subviews: subviews)) {
            subview.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(at origin: CGPoint, width proposed: CGFloat?, subviews: Subviews) -> [CGRect] {
        guard subviews.count == 3 else { return subviews.map { _ in CGRect(origin: origin, size: .zero) } }
        let leading = subviews[0].sizeThatFits(.unspecified), trailing = subviews[2].sizeThatFits(.unspecified)
        let keys = leading.width + trailing.width
        let width = max(keys, proposed.flatMap { $0.isFinite ? $0 : nil } ?? (keys + minimumFieldWidth))
        let inline = canShareRow && width - keys >= minimumFieldWidth
        let inset: CGFloat = inline ? NativeAgentSpacing.xs : 10
        let fieldX = origin.x + inset + (inline ? leading.width : 0)
        let fieldWidth = width - 2 * inset - (inline ? keys : 0)
        let field = subviews[1].sizeThatFits(ProposedViewSize(width: fieldWidth, height: nil))
        let row = max(leading.height, trailing.height)
        let height = inline ? max(row, field.height) : field.height + NativeAgentSpacing.xs + row
        let bottom = origin.y + height
        return [CGRect(x: origin.x, y: bottom - leading.height, width: leading.width, height: leading.height),
                CGRect(x: fieldX, y: origin.y, width: fieldWidth, height: field.height),
                CGRect(x: origin.x + width - trailing.width, y: bottom - trailing.height, width: trailing.width, height: trailing.height)]
    }
}
