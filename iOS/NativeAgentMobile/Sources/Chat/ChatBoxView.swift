import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `ChatBoxView.swift` | The box as it is drawn and what stands above it: each part reads its own (the field its words, the keys what is running, the queue what waits), so nothing that lands elsewhere draws the field again; the voice and send keys keep one place, Stop comes in beside them, and a part with nothing to show takes no room; at accessibility text sizes a tall foot scrolls in the available room |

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
            FootRows {
                ChatElsewhereLine()
                PhoneAskLine()
                WaitingCard(isTyping: box.isFocused, transcript: transcript)
                VoiceWords()
            }
            .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { transcript.endsAtFoot = $0 }
            GlassEffectContainer(spacing: NativeAgentMobileTheme.Spacing.md) { ChatBoxView(box: box, transcript: transcript) }
        }
        .padding(.horizontal, NativeAgentMobileTheme.Spacing.lg)
        .padding(.bottom, NativeAgentMobileTheme.Spacing.sm)
    }
}

private struct FootRows: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = sizes(proposal.width, subviews)
        return CGSize(width: proposal.width ?? sizes.map(\.width).max() ?? 0, height: sizes.map { Self.room($0) }.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var top = bounds.minY
        for (subview, size) in zip(subviews, sizes(bounds.width, subviews)) {
            subview.place(at: CGPoint(x: bounds.midX, y: top), anchor: .top, proposal: ProposedViewSize(size))
            top += Self.room(size)
        }
    }

    private func sizes(_ width: CGFloat?, _ subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
    }

    private static func room(_ size: CGSize) -> CGFloat { size.height > 0 ? size.height + NativeAgentSpacing.sm : 0 }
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
                guard let pairing, pairing == store.currentPairing else { return }
                store.requestStop(in: session, runs: [run], pairing: pairing)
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
        let send = { if box.draft === draft, draft.timesPut == revision, box.send(using: client, viewpoint: transcript.viewpoint) { transcript.goToLatest() } }
        let isLarge = dynamicTypeSize.isAccessibilitySize
        let isUnpaired = store.currentPairing == nil && !ChatSample.isOn
        VStack(spacing: 8) {
            if let held = box.draft.inHand { MobileHeldLine(held: held) { if box.draft === draft { box.hold(nil) } } }
            if !box.attachments.isEmpty || box.isLoadingPhotos { ChatBoxAttachments(box: box) }
            ChatUnsentSpeech(transcript: transcript)
            ChatQueue(box: box, transcript: transcript)
            if isUnpaired {
                let saved = box.session.flatMap { store.draft(in: $0) }
                ChatConnectionLine(unpaired: true, saved: saved.map { $0.text == draft.text && $0 == FirstQuestion.shared.saved } ?? false)
            } else if !draft.isEmpty, client.pairingStore?.isICloudPaired == false {
                ChatConnectionLine(unpaired: false, saved: false)
            }
            ComposerRows(canShareRow: draft.isEmpty && !isLarge, minimumFieldWidth: minimumFieldWidth) {
                MobileAttachmentMenu(box: box)
                    .accessibilitySortPriority(3)
                MobileChatComposerField(box: box, draft: box.draft, placeholder: placeholder, focused: $box.isFocused,
                                        room: isLarge ? transcript.roomHeight : nil,
                                        isSwitchingSession: store.isSwitchingSession, onSubmit: send)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilitySortPriority(2)
                ChatStopKey()
                    .accessibilitySortPriority(1)
                HStack(spacing: 2) {
                    VoiceKey(box: box)
                    if isUnpaired {
                        PhoneOpens(PhoneThing(.settings(connection: true))) {
                            Image(systemName: "gearshape").frame(width: 44, height: 44)
                        }.accessibilityLabel("Set up Mac connection")
                    } else { ChatSendKey(box: box, send: send) }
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

private struct ChatConnectionLine: View {
    let unpaired: Bool
    let saved: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if unpaired {
                if saved { Text(PhoneDevice.savedLine).font(.footnote.weight(.semibold)) }
                Text(iCloudBridge.shared.pairingKeyRead?.line("Refresh connection") ?? "Open NativeAgent on your Mac, then refresh the connection here.")
                    .font(.footnote)
            } else {
                Text("To " + (PhoneHand.shared.macName ?? "your Mac")).font(.caption).foregroundStyle(AlivePalette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, ComposerRows.inset)
        .padding(.top, 8)
    }
}

private struct ChatStopKey: View {
    private let store = ChatStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isReplying = store.canStop || ChatSample.isStreaming
        let side = NativeAgentMobileTheme.Layout.controlHeight
        Button {
            guard !ChatSample.isOn else { return }
            store.stop()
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
            .geometryGroup()
        }
        .disabled(!isReplying)
        .accessibilityHidden(!isReplying)
        .accessibilityLabel("Stop generation")
        .frame(width: isReplying ? side : 0, alignment: .trailing)
    }
}

private struct ChatSendKey: View {
    let box: ChatBox
    let send: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let canSend = box.canSend
        let side = NativeAgentMobileTheme.Layout.controlHeight
        Button(action: send) {
            Image(systemName: "arrow.up")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(canSend ? AlivePalette.room : AlivePalette.secondary)
                .frame(width: 36, height: 36)
                .background(canSend ? AlivePalette.text : AlivePalette.softFill, in: Circle())
                .frame(width: side, height: side)
                .contentShape(Rectangle())
                .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: canSend)
                .geometryGroup()
        }
        .disabled(!canSend)
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityLabel("Send message")
    }
}

private struct ChatUnsentSpeech: View {
    let transcript: MobileTranscriptHandle
    private let store = ChatStore.shared
    @Environment(PairedMacClient.self) private var client

    var body: some View {
        ForEach(store.unsentSpeechForSelectedSession) { spoken in
            UnsentSpeechCard(spoken: spoken, isReady: !store.isSwitchingSession,
                             isElsewhere: store.belongsElsewhere(spoken),
                             edit: { store.editUnsentSpeech(spoken.id, text: $0) },
                             send: {
                                 if case .accepted = store.sendUnsentSpeech(spoken.id, client: client, controls: .phone, viewpoint: transcript.viewpoint) {
                                     transcript.goToLatest()
                                 }
                             },
                             discard: { store.discardUnsentSpeech(spoken.id) })
        }
    }
}

private struct ChatBoxAttachments: View {
    let box: ChatBox

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(box.attachments) { file in
                    if let photo = box.photos[file.id] {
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
                                box.remove(file.id)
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
                    } else {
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
                }
                if box.isLoadingPhotos {
                    Label("Loading photos", systemImage: "photo")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AlivePalette.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(AlivePalette.fill, in: Capsule())
                }
            }
            .padding(.horizontal, 2)
            .padding(.top, 6)
        }
    }
}

private struct ComposerRows: Layout {
    static let inset: CGFloat = 10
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
        guard subviews.count == 4 else { return subviews.map { _ in CGRect(origin: origin, size: .zero) } }
        let leading = subviews[0].sizeThatFits(.unspecified), trailing = subviews[3].sizeThatFits(.unspecified)
        let stop = subviews[2].sizeThatFits(.unspecified)
        let keys = leading.width + trailing.width
        let width = max(keys, proposed.flatMap { $0.isFinite ? $0 : nil } ?? (keys + minimumFieldWidth))
        let inline = canShareRow && width - keys >= minimumFieldWidth
        let inset = inline ? NativeAgentSpacing.xs : Self.inset
        let fieldX = origin.x + inset + (inline ? leading.width : 0)
        let fieldWidth = width - 2 * inset - (inline ? keys + stop.width : 0)
        let field = subviews[1].sizeThatFits(ProposedViewSize(width: fieldWidth, height: nil))
        let row = max(leading.height, trailing.height)
        let height = inline ? max(row, field.height) : field.height + NativeAgentSpacing.xs + row
        let bottom = origin.y + height, keysX = origin.x + width - trailing.width
        return [CGRect(x: origin.x, y: bottom - leading.height, width: leading.width, height: leading.height),
                CGRect(x: fieldX, y: origin.y, width: fieldWidth, height: field.height),
                CGRect(x: keysX - stop.width, y: bottom - stop.height, width: stop.width, height: stop.height),
                CGRect(x: keysX, y: bottom - trailing.height, width: trailing.width, height: trailing.height)]
    }
}
