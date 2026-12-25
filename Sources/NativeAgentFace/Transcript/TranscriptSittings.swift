import NativeAgentShared
import SwiftUI
// Blueprint: | `TranscriptSittings.swift` | The talk from above as it is drawn: the page draws back and lets its sittings through round the place under the fingers, each a button with its time as the page says it, its first words and the small pictures made in it; pinched or pressed it opens, the arrow keys go from one to the next when it was asked for by key, VoiceOver reads each as one, and with Reduce Motion the two only cross-fade |

struct TranscriptSeenFromAbove: ViewModifier {
    let above: TranscriptFromAbove?
    let topInset: CGFloat
    let bottomInset: CGFloat

    private static let drawsBack: CGFloat = 0.14

    func body(content: Content) -> some View {
        let still = NativeAgentMotion.reducesMotion
        let distance = above?.distance ?? 0, anchor = UnitPoint(x: 0.5, y: above?.height ?? 0.5)
        let gone = above.map { $0.opening ? 1 : $0.sittings.isEmpty ? 0 : distance } ?? 0
        content
            .scaleEffect(still ? 1 : 1 - Self.drawsBack * distance, anchor: anchor)
            .opacity(1 - gone)
            .allowsHitTesting(above?.isAbove != true)
            .accessibilityHidden(above?.isAbove == true)
            .overlay {
                if let above, above.isOpen, !above.sittings.isEmpty {
                    TranscriptSittings(above: above, topInset: topInset, bottomInset: bottomInset, nears: still ? 0 : Self.drawsBack)
                        .opacity(distance)
                        .allowsHitTesting(above.isAbove)
                        .accessibilityHidden(!above.isAbove)
                        .transition(.opacity)
                }
            }
    }
}

private struct TranscriptSittings: View {
    let above: TranscriptFromAbove
    let topInset: CGFloat
    let bottomInset: CGFloat
    let nears: CGFloat

    private final class Frames {
        var frames: [String: CGRect] = [:]
    }

    private nonisolated static let space = "sittings"
    @State private var seats = Frames()
    @State private var lead: CGFloat = 0
    @State private var picked: String?
    @FocusState private var keys: Bool
    @AccessibilityFocusState private var spoken: String?

    var body: some View {
        GeometryReader { room in
            ScrollViewReader { reader in
                ScrollView { sittings(in: room.size.height) }
                    .coordinateSpace(.named(Self.space))
                    .defaultScrollAnchor(.bottom)
                    .mask { edges }
                    .focusable(above.takesKeys)
                    .focusEffectDisabled()
                    .focused($keys)
                    .onMoveCommand { move($0, reader) }
                    .onKeyPress(keys: [.return, .space]) { _ in press(picked, in: room.size.height) }
                    .onAppear {
                        picked = above.reading
                        if let reading = above.reading { reader.scrollTo(reading, anchor: UnitPoint(x: 0.5, y: above.height)) }
                        Task {
                            above.listStands(true)
                            if above.takesKeys { keys = true }
                        }
                    }
                    .onDisappear { above.listStands(false) }
            }
        }
        .onChange(of: keys) { _, now in above.hasKeys = now }
        .onChange(of: above.isSettled) { _, now in if now { spoken = above.reading } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("This conversation from above")
    }

    private func sittings(in height: CGFloat) -> some View {
        let near = nears * (1 - above.distance), held = above.height * height
        let shift = nears == 0 ? 0 : lead * (1 - above.distance) * (1 + near)
        return LazyVStack(spacing: 0) {
            ForEach(above.sittings) { sitting in
                Button { press(sitting.id, in: height) } label: { SittingFace(sitting: sitting) }
                    .buttonStyle(SittingPress(picked: keys && picked == sitting.id))
                    .padding(.vertical, NativeAgentSpacing.xs)
                    .visualEffect { card, seat in
                        card.scaleEffect(1 + near)
                            .offset(y: (seat.frame(in: .named(Self.space)).midY - held) * near + shift)
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(MagnifyGesture()
                        .onChanged { pinch in
                            let seat = seats.frames[sitting.id] ?? .zero
                            if !above.opening { lead = 0 }
                            above.pull(pinch.magnification, into: sitting, at: (seat.minY + pinch.startLocation.y) / max(1, height), top: seat.minY)
                        }
                        .onEnded { _ in above.letGoSitting() })
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frame in
                        seats.frames[sitting.id] = frame
                        guard sitting.id == above.reading, !above.isSettled else { return }
                        let hand = above.height * height
                        lead = hand < frame.minY ? hand - frame.minY : max(0, hand - frame.maxY)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(SittingFace.spoken(sitting))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { press(sitting.id, in: height) }
                    .accessibilityFocused($spoken, equals: sitting.id)
                    .id(sitting.id)
            }
        }
        .padding(.horizontal, TranscriptMetrics.gutter)
        .frame(maxWidth: TranscriptMetrics.column)
        .frame(maxWidth: .infinity)
        .padding(.top, topInset + TranscriptMetrics.topFade)
        .padding(.bottom, bottomInset + NativeAgentSpacing.sm)
    }

    private var edges: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: topInset)
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: TranscriptMetrics.topFade)
            Color.black
            if bottomInset > 0 {
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: min(bottomInset, TranscriptMetrics.bottomFade))
                Color.clear.frame(height: max(0, bottomInset - TranscriptMetrics.bottomFade))
            }
        }
    }

    @discardableResult
    private func press(_ id: String?, in height: CGFloat) -> KeyPress.Result {
        guard let sitting = above.sittings.first(where: { $0.id == id }) else { return .ignored }
        let seat = seats.frames[sitting.id] ?? CGRect(x: 0, y: height / 2, width: 0, height: 0)
        lead = 0
        above.press(sitting, at: seat.midY / max(1, height), top: seat.minY)
        return .handled
    }

    private func move(_ direction: MoveCommandDirection, _ reader: ScrollViewProxy) {
        guard let at = above.sittings.firstIndex(where: { $0.id == picked }) else { return }
        let next: Int
        switch direction {
        case .up: next = at - 1
        case .down: next = at + 1
        default: return
        }
        guard above.sittings.indices.contains(next) else { return }
        let sitting = above.sittings[next].id
        NativeAgentMotion.show(.moved) {
            picked = sitting
            reader.scrollTo(sitting, anchor: UnitPoint(x: 0.5, y: 0.5))
        }
    }
}

private struct SittingFace: View {
    let sitting: TalkSitting
    private static let side: CGFloat = 56

    static func spoken(_ sitting: TalkSitting) -> String {
        let pictures = sitting.pictures.count + sitting.morePictures
        return [TranscriptRenderer.gapLabel(sitting.began), sitting.words, pictures == 0 ? nil : pictures == 1 ? "1 picture" : "\(pictures) pictures"]
            .compactMap { $0 }.joined(separator: ". ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            Text(TranscriptRenderer.gapLabel(sitting.began)).font(ShellType.caption).foregroundStyle(ShellInk.quiet)
            Text(sitting.words).font(ShellType.body).foregroundStyle(sitting.isUsers ? ShellInk.text : ShellInk.quiet)
                .lineLimit(2).multilineTextAlignment(.leading)
            if !sitting.pictures.isEmpty {
                HStack(spacing: NativeAgentSpacing.xs) {
                    ForEach(sitting.pictures, id: \.id) { picture in
                        MessageLocalImageAttachmentView(attachment: picture, fills: true).frame(width: Self.side, height: Self.side)
                    }
                    if sitting.morePictures > 0 {
                        Text("and \(sitting.morePictures) more").font(ShellType.caption).foregroundStyle(ShellInk.quiet)
                    }
                }
                .allowsHitTesting(false)
                .padding(.top, NativeAgentSpacing.xs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(NativeAgentShellLayout.plateInsets)
    }
}

private struct SittingPress: ButtonStyle {
    let picked: Bool

    func makeBody(configuration: Configuration) -> some View { SittingPlate(configuration: configuration, picked: picked) }
}

private struct SittingPlate: View {
    let configuration: ButtonStyleConfiguration
    let picked: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous)
        let lifted = hovering || picked || configuration.isPressed
        configuration.label
            .background(lifted ? (configuration.isPressed ? NativeAgentShell.pressedFill : NativeAgentShell.quietFill) : .clear, in: shape)
            .houseInset(in: shape)
            .plateWords()
            .contentShape(shape)
            .gives(configuration.isPressed, to: NativeAgentMotion.pressScaleRow)
            .onHover { hovering = $0 }
            .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: lifted)
    }
}
