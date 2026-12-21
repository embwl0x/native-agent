import NativeAgentShared
import SwiftUI
import AppKit
// Blueprint: | `NativeAgentDesign.swift` | Shell layout values and shared surfaces: the house inset, glass surface and sheet ground, the `shellCard`, `shellPlate`, `shellControlSurface` and `quietCard` recipes, the page column, the waiting dot (its breathing halo a layer animation, never a main-thread frame), and the room's sheet and lamp |

extension View {
    func houseInset<S: InsettableShape>(in shape: S, fill: Color = TodayPalette.cardFill) -> some View {
        modifier(HouseInset(shape: shape, fill: fill))
    }

    func shellCard() -> some View {
        houseInset(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous))
    }

    func shellPlate() -> some View {
        houseInset(in: RoundedRectangle(cornerRadius: ShellRadius.plate, style: .continuous))
    }

    func shellControlSurface() -> some View {
        houseInset(in: RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous))
    }

    func houseSheet() -> some View {
        presentationBackground(TodayPalette.sheetFill)
    }

    func quietCard<S: InsettableShape>(in shape: S) -> some View {
        houseInset(in: shape, fill: QuietCard.fill)
    }

    func pageColumn(inset: CGFloat = NativeAgentSpacing.pageInset, alignment: Alignment = .leading) -> some View {
        frame(maxWidth: .infinity, alignment: alignment)
            .padding(.horizontal, inset)
            .frame(maxWidth: TodayMetrics.contentWidth, alignment: alignment)
            .frame(maxWidth: .infinity)
    }
}

private struct HouseInset<S: InsettableShape>: ViewModifier {
    let shape: S
    let fill: Color
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(fill, in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(QuietCard.rim(increasedContrast: contrast == .increased), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

struct HouseGlassContainer<Content: View>: View {
    var spacing: CGFloat? = nil
    @ViewBuilder var content: () -> Content
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead

    var body: some View {
        if quietOffscreenRead {
            content()
        } else {
            GlassEffectContainer(spacing: spacing, content: content)
        }
    }
}

enum HouseGlass {
    static let plate: Glass = .clear.tint(plateTint)
    private static let plateTint = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.black.withAlphaComponent(0.28)
            : NSColor.white.withAlphaComponent(0.58)
    })
}

extension View {
    func houseSurface<S: Shape>(
        in shape: S,
        interactive: Bool = false,
        opaqueFill: Color? = TodayPalette.cardFill
    ) -> some View {
        modifier(HouseSurface(shape: shape, interactive: interactive, opaqueFill: opaqueFill))
    }
}

private struct HouseSurface<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let opaqueFill: Color?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.hudInk) private var hud

    @ViewBuilder func body(content: Content) -> some View {
        if hud { content.hudGlass(in: shape) } else { house(content) }
    }

    private func house(_ content: Content) -> some View {
        let opaque = reduceTransparency || quietOffscreenRead
        let showRim = (opaque && opaqueFill != nil) || contrast == .increased || activeState == .inactive
        return content
            .background {
                if opaque, let opaqueFill { shape.fill(opaqueFill) }
            }
            .glassEffect(opaque ? .identity : HouseGlass.plate.interactive(interactive), in: shape)
            .overlay {
                if showRim {
                    shape.stroke(QuietCard.rim(increasedContrast: !opaque || contrast == .increased), lineWidth: 1)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
            }
    }
}


struct NeedsYouDot: View {
    var body: some View {
        Circle()
            .fill(NativeAgentShell.needsYou)
            .frame(width: NativeAgentShellLayout.waitingDot, height: NativeAgentShellLayout.waitingDot)
            .accessibilityHidden(true)
    }
}

struct PulsingDot: View {
    let color: Color
    var size: CGFloat = 8
    var animates: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shouldAnimate = animates && !reduceMotion

        ZStack {
            if shouldAnimate {
                PulseHalo(color: color).frame(width: size * 2.2, height: size * 2.2)
            }
            Circle().fill(color)
                .frame(width: size, height: size)
                .shadow(color: shouldAnimate ? color.opacity(0.45) : .clear, radius: shouldAnimate ? 2 : 0)
        }
        .frame(width: size, height: size)
    }
}

private struct PulseHalo: NSViewRepresentable {
    let color: Color

    func makeNSView(context: Context) -> Halo { Halo() }
    func updateNSView(_ view: Halo, context: Context) { view.ring.fillColor = NSColor(color).withAlphaComponent(0.35).cgColor }

    final class Halo: NSView {
        let ring = CAShapeLayer()

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            ring.opacity = 0
            layer?.addSublayer(ring)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            guard bounds.width > 0, bounds.height > 0 else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            ring.frame = bounds
            ring.path = CGPath(ellipseIn: bounds, transform: nil)
            ring.contentsScale = window?.backingScaleFactor ?? 2
            CATransaction.commit()
            guard ring.animation(forKey: "breathe") == nil else { return }
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.5
            scale.toValue = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.6
            fade.toValue = 0
            let breathe = CAAnimationGroup()
            breathe.animations = [scale, fade]
            breathe.duration = NativeAgentMotion.breatheDuration
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breathe.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            ring.add(breathe, forKey: "breathe")
        }
    }
}


struct ShellGlass: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}

struct ShellSheet: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if reduceTransparency || quietOffscreenRead {
                NativeAgentShell.room
            } else {
                ShellGlass(material: .underWindowBackground)
                NativeAgentShell.room.opacity(colorScheme == .dark ? 0.74 : 0.66)
            }
        }
        .ignoresSafeArea()
    }
}

struct ShellLamp: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
            RadialGradient(
                colors: [
                    Color(red: 1.0, green: 0.86, blue: 0.62).opacity(0.22),
                    Color(red: 1.0, green: 0.86, blue: 0.62).opacity(0.06),
                    .clear,
                ],
                center: UnitPoint(x: 0.38, y: 0.24),
                startRadius: 0,
                endRadius: 820
            )
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
            .ignoresSafeArea()
        }
    }
}

enum NativeAgentShellLayout {
    static let railWidth: CGFloat = 112
    static let railItemHeight: CGFloat = 44
    static let barInset = NativeAgentSpacing.xs
    static let barWidth: CGFloat = 2
    static let barHeight: CGFloat = 20
    static let waitingDot: CGFloat = 6
    static let focusRingWidth: CGFloat = 2
    static let composerClearanceMax: CGFloat = 320
    static let railWordInset = NativeAgentSpacing.lg
    static let titleBarInset: CGFloat = 28
    static let columnHeaderTopInset = NativeAgentSpacing.sm
    static let columnHeaderMinHeight: CGFloat = 28
    static let conversationsWidth: CGFloat = 288
    static let conversationsInset = NativeAgentSpacing.md
    static let listRowHeight = railItemHeight
    static let roomColumn: CGFloat = NativeAgentSpacing.chatRoomWidth
    static let roomGutter = TranscriptLook.Mac.roomGutter
    static let replyMaxWidth: CGFloat = roomColumn - 2 * roomGutter
    static var roomLeadingInset: CGFloat { roomGutter }
    static var roomTrailingInset: CGFloat { roomGutter }
    static let roomAlignment: Alignment = .top
    static let composerRadius = ShellRadius.pane
    static let railPlateRadius = ShellRadius.plate
    static let railPlateInset = NativeAgentSpacing.sm
    static let controlHeight: CGFloat = 24
    static let sendButtonSize: CGFloat = 36
    static let glyphButtonSize: CGFloat = 32
    static let dotGap = waitingDot
    static let menuWidth: CGFloat = 320
    static let menuMaxHeight: CGFloat = 280
    static let menuRowHeight: CGFloat = 22
    static let popoverWidth = menuWidth
    static let blurbWidth: CGFloat = 460
    static let avatarSize: CGFloat = 30
    static let avatarLargeSize = sendButtonSize
    static let orbSize: CGFloat = 64
    static let orbMarkSize: CGFloat = 52
    static let tourRailWidth: CGFloat = 180
    static let tourRailRowHeight: CGFloat = 30
    static let plateGap = NativeAgentSpacing.sm
    static let plateInsets = EdgeInsets(
        top: NativeAgentSpacing.md, leading: NativeAgentSpacing.lg,
        bottom: NativeAgentSpacing.md, trailing: NativeAgentSpacing.lg
    )
    static let replyLineSpacing = TranscriptLook.Mac.replyLineSpacing
    static let hoverBarStrip: CGFloat = 30
    static let composerClearanceMargin = NativeAgentSpacing.md
    static let userBubbleCorners = RectangleCornerRadii(
        topLeading: ShellRadius.card, bottomLeading: ShellRadius.card,
        bottomTrailing: ShellRadius.card, topTrailing: ShellRadius.card
    )
}
