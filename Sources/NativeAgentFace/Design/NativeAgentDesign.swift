import NativeAgentShared
import SwiftUI
import AppKit
// Blueprint: | `NativeAgentDesign.swift` | Shell layout values and shared surfaces: the house inset, glass surface and sheet ground, the `shellCard`, `shellPlate` and `shellControlSurface` recipes, and the room's sheet and lamp |

extension View {
    func sheetCloseButton() -> some View {
        buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .foregroundStyle(Color(nsColor: .controlTextColor))
            .accessibilityLabel("Close")
    }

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
        presentationBackground(TodayPalette.cardFill)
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
                shape.strokeBorder(contrast == .increased ? NativeAgentShell.hairline : TodayPalette.cardStroke, lineWidth: 1)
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
                    shape.stroke(opaque && contrast != .increased ? TodayPalette.cardStroke : NativeAgentShell.hairline, lineWidth: 1)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
            }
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
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    let t = NativeAgentMotion.loopPhase(at: context.date, period: NativeAgentMotion.breatheDuration)
                    let eased = t * t * (3 - 2 * t)
                    Circle().fill(color.opacity(0.35))
                        .frame(width: size * 2.2, height: size * 2.2)
                        .scaleEffect(0.5 + 0.5 * eased)
                        .opacity(0.6 * (1 - eased))
                }
            }
            Circle().fill(color)
                .frame(width: size, height: size)
                .shadow(color: shouldAnimate ? color.opacity(0.45) : .clear, radius: shouldAnimate ? 2 : 0)
        }
        .frame(width: size, height: size)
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
    static let barInset: CGFloat = 4
    static let composerClearanceMax: CGFloat = 320
    static let railWordInset: CGFloat = 14
    static let titleBarInset: CGFloat = 28
    static let columnHeaderTopInset: CGFloat = 6
    static let columnHeaderMinHeight: CGFloat = 28
    static let conversationsWidth: CGFloat = 288
    static let conversationsInset: CGFloat = 12
    static let listRowHeight: CGFloat = 46
    static let roomColumn: CGFloat = NativeAgentSpacing.chatRoomWidth
    static let replyMaxWidth: CGFloat = 708
    static let roomGutter = TranscriptLook.Mac.roomGutter
    static var roomLeadingInset: CGFloat { roomGutter }
    static var roomTrailingInset: CGFloat { roomGutter }
    static let roomAlignment: Alignment = .top
    static let composerRadius = ShellRadius.pane
    static let railPlateRadius = ShellRadius.plate
    static let railPlateInset: CGFloat = 10
    static let controlHeight: CGFloat = 24
    static let plateGap: CGFloat = 10
    static let plateInsets = EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
    static let replyLineSpacing = TranscriptLook.Mac.replyLineSpacing
    static let hoverBarStrip: CGFloat = 30
    static let composerClearanceMargin: CGFloat = 12
    static let userBubbleCorners = RectangleCornerRadii(
        topLeading: 14, bottomLeading: 14, bottomTrailing: 4, topTrailing: 14
    )
}
