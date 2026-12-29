// Blueprint: | `HUDGlass.swift` | `HUDGlass`: the one material every HUD pane and every surface inside one is drawn in (a ground, resting sheen, a 1 pt rim), coated by the look in force (`Coat`: today's black at 0.67 with a white sheen and rim when no look is set, else the legible ground `GlassLook` draws, its rim, sheen, lifted outline, shadow and status well taking their colour from it, crossfading to a new look unless Reduce Motion is on), with depth by state (flat at rest; the surface under the pointer in the pane that owns the click risen a hair; deepest while lifted, its outline concentric with the glass; set down from raised to rest over the glide), each surface's rim lit at its point nearest the pointer (`HUDGlassFeel`, the pointer in the pane's own coordinates, lighting the rim or breaking it while presses pass through, the break still under Reduce Motion: depth follows only which surfaces the pointer is in, `under`, the pane's ownership, the lift and the set-down), animating only while its surface shows and Reduce Motion is off, the look's solid ground under Reduce Transparency and in offscreen reads, one plain white 1 pt line under Increase Contrast, the resting rim under Reduce Motion; the words' dark edge (`hudInk`, today's faint halo, deepening and widening with a clearer look as `GlassLook.edge` says, the edge the legibility law counts on), their white ink at three levels, the third no fainter than the second so every word on the glass keeps the legibility law's 4.5:1 (`hudWords`, for a live pane, its drawn capture and a view the transcript hosts on the glass alike, a no-op when off so a hosted view keeps its identity and state as the HUD comes and goes, naming the secondary level as the drawings' quiet ink so a chart's or canvas's captions and a pane's title wear it exactly; `plateWords`, the shell's own inks again on an opaque plate the glass carries, such as a card or an attachment chip) and a dark well that keeps status words legible over any desktop (`hudStatusWell`, at least as deep as the words' edge, nothing outside the HUD); a surface carried by the glass around it (`hudCarried`, the presence card inside its places) draws none of its own |

import AppKit
import NativeAgentShared
import Observation
import SwiftUI

enum HUDGlass {
    static let space = "HUDGlass.pane"

    static let ground: Double = GlassLook.coat
    static let solidWhite: Double = GlassLook.solidFloor
    static let solid = Color(white: solidWhite)
    static let nestedGround: Double = GlassLook.nestedCoat
    static let sheenFade: Double = 0.02
    static let sheenReturn: Double = 0.07
    static let lightTint: Double = 0.35
    static let shadeDepth: Double = 0.5

    static let secondaryInk: Double = GlassLook.secondaryInk
    static let tertiaryInk: Double = GlassLook.secondaryInk
    static let halo: Double = GlassLook.halo
    static let haloRadius = CGFloat(GlassLook.haloRadius)
    static let statusWell: Double = 0.55
    static let wash: Double = GlassLook.wash

    static let rimWidth: CGFloat = 2
    static let rimRest: Double = 0.36
    static let rimRaised: Double = 0.56
    static let rimContrast: Double = 0.8
    static let rimLight: Double = 0.9
    static let rimReach: CGFloat = 120
    static let approach: CGFloat = NativeAgentSpacing.xl
    static let lightIn = Animation.easeOut(duration: NativeAgentMotion.quickDuration)
    static let lightOut = Animation.easeOut(duration: NativeAgentMotion.standardDuration)

    static let hoverDepth: Double = 0.35
    static let setDownDepth: Double = 0.7
    static let rise = NativeAgentMotion.liftCurve
    static let shadowOpacity: Double = 0.45
    static let shadowRadius: CGFloat = 9
    static let shadowDrop: CGFloat = 4

    static let liftOutline: CGFloat = 4

    struct Reach {
        let rim: UnitPoint
        let strength: Double
    }

    static func reach(of pointer: CGPoint, on frame: CGRect) -> Reach {
        guard frame.width > 0, frame.height > 0 else { return Reach(rim: .center, strength: 0) }
        let width = frame.width, height = frame.height
        let x = pointer.x - frame.minX, y = pointer.y - frame.minY
        let inside = x >= 0 && x <= width && y >= 0 && y <= height
        var rim = CGPoint(x: min(max(x, 0), width), y: min(max(y, 0), height))
        if inside {
            let left = x, right = width - x, top = y, bottom = height - y
            let least = min(left, right, top, bottom)
            if least == left { rim.x = 0 } else if least == right { rim.x = width } else if least == top { rim.y = 0 } else { rim.y = height }
        }
        let away = inside ? 0 : hypot(x - rim.x, y - rim.y)
        return Reach(rim: UnitPoint(x: rim.x / width, y: rim.y / height),
                     strength: max(0, 1 - Double(away / approach)))
    }

    struct Coat: Equatable {
        let ground: Color
        let opacity: Double
        let light: Color
        let shade: Color
        let solid: Color
        let halo: Double
        let haloRadius: CGFloat
        let well: Double

        static let standard = Coat(ground: .black, opacity: HUDGlass.ground, light: .white, shade: .black, solid: HUDGlass.solid,
                                   halo: HUDGlass.halo, haloRadius: HUDGlass.haloRadius, well: HUDGlass.statusWell)

        static func of(_ look: GlassLook?) -> Coat {
            guard let look else { return standard }
            let drawn = look.drawn
            let red = drawn.red, green = drawn.green, blue = drawn.blue
            let high = max(red, green, blue), span = high - min(red, green, blue)
            var hue = span == 0 ? 0 : high == red ? (green - blue) / span : high == green ? (blue - red) / span + 2 : (red - green) / span + 4
            hue = (hue / 6).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
            let saturation = high > 0 ? span / high : 0
            let lift = { (value: Double) in HUDGlass.solidWhite + (1 - HUDGlass.solidWhite) * value }
            let ground = Color(.sRGB, red: red, green: green, blue: blue)
            return Coat(ground: ground, opacity: 1 - drawn.clearness,
                        light: Color(hue: hue, saturation: saturation * HUDGlass.lightTint, brightness: 1),
                        shade: Color(hue: hue, saturation: saturation, brightness: high * HUDGlass.shadeDepth),
                        solid: Color(.sRGB, red: lift(red), green: lift(green), blue: lift(blue)),
                        halo: drawn.edge, haloRadius: CGFloat(drawn.edgeRadius),
                        well: max(HUDGlass.statusWell, drawn.edge))
        }

        var sheen: LinearGradient {
            LinearGradient(colors: [light.opacity(GlassLook.sheenPeak), light.opacity(HUDGlass.sheenFade), light.opacity(HUDGlass.sheenReturn)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

@MainActor
@Observable
final class HUDGlassFeel {
    @ObservationIgnored lazy var markPhases = AgentMarkField.Phases()
    var measuring = false
    private(set) var owns = false
    var yielding = false
    private(set) var lit = false
    private(set) var pointer = CGPoint.zero
    private(set) var setDowns = 0
    private(set) var under: Set<UUID> = []
    private(set) var surfaces: [UUID: CGRect] = [:]

    func own(_ owns: Bool) {
        if self.owns != owns { self.owns = owns }
    }

    private static let reach = HUDPanel.margin - HUDGlass.approach

    func needsLight(at point: CGPoint, in pane: CGRect) -> Bool {
        let near = pane.insetBy(dx: Self.reach, dy: Self.reach).contains(point)
        return near != lit || near && (point.x - pane.minX != pointer.x || pane.maxY - point.y != pointer.y)
    }

    func follow(_ point: CGPoint, in pane: CGRect) {
        let near = pane.insetBy(dx: Self.reach, dy: Self.reach).contains(point)
        if near { pointer = CGPoint(x: point.x - pane.minX, y: pane.maxY - point.y) }
        if lit != near { lit = near }
        settle()
    }

    func lay(_ surface: UUID, _ frame: CGRect?) {
        surfaces[surface] = frame
        if frame == nil, under.contains(surface) { under.remove(surface) }
        settle()
    }

    private func settle() {
        for (id, frame) in surfaces {
            let inside = lit && frame.contains(pointer)
            if under.contains(id) != inside {
                if inside { under.insert(id) } else { under.remove(id) }
            }
        }
    }

    func setDown() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        setDowns &+= 1
    }
}

extension EnvironmentValues {
    @Entry var hudInk: Bool = false
    @Entry var hudLifted: Bool = false
    @Entry var hudSurfaced: Bool = false
    @Entry var hudCarried: Bool = false
    @Entry var hudPane: HUDPane? = nil
    @Entry var hudFeel: HUDGlassFeel? = nil
    @Entry var hudCoat: HUDGlass.Coat = .standard
}

extension View {
    func hudInk() -> some View {
        modifier(HUDInkHalo())
    }

    func hudWords(_ on: Bool = true) -> some View {
        modifier(HUDWords(on: on))
    }

    func plateWords() -> some View {
        foregroundStyle(ShellInk.text, ShellInk.quiet, ShellInk.faint)
            .environment(\.faceSecondaryInk, nil)
            .environment(\.hudInk, false)
    }

    func hudStatusWell() -> some View {
        modifier(HUDStatusWell())
    }

    func hudGlass(in shape: some Shape) -> some View {
        modifier(HUDGlassSurface(shape: shape))
    }
}

private struct HUDWords: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        content
            .transformEnvironment(\.hudInk) { if on { $0 = true } }
            .transformEnvironment(\.faceSecondaryInk) { if on { $0 = .white.opacity(HUDGlass.secondaryInk) } }
            .foregroundStyle(on ? AnyShapeStyle(Color.white) : AnyShapeStyle(HierarchicalShapeStyle.primary),
                             on ? AnyShapeStyle(Color.white.opacity(HUDGlass.secondaryInk)) : AnyShapeStyle(HierarchicalShapeStyle.secondary),
                             on ? AnyShapeStyle(Color.white.opacity(HUDGlass.tertiaryInk)) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
    }
}

private struct HUDInkHalo: ViewModifier {
    @Environment(\.hudSurfaced) private var surfaced
    @Environment(\.hudCoat) private var coat

    func body(content: Content) -> some View {
        if surfaced {
            content
        } else {
            content
                .shadow(color: .black.opacity(coat.halo), radius: coat.haloRadius)
                .environment(\.hudSurfaced, true)
        }
    }
}

private struct HUDStatusWell: ViewModifier {
    @Environment(\.hudInk) private var hud
    @Environment(\.hudCoat) private var coat

    func body(content: Content) -> some View {
        if hud {
            content
                .padding(.horizontal, NativeAgentSpacing.xs)
                .background(coat.shade.opacity(coat.well),
                            in: RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous))
        } else {
            content
        }
    }
}

private struct HUDGlassSurface<S: Shape>: ViewModifier {
    let shape: S
    @State private var id = UUID()
    @Environment(\.hudInk) private var ink
    @Environment(\.hudLifted) private var lifted
    @Environment(\.hudSurfaced) private var surfaced
    @Environment(\.faceDrawing) private var drawing
    @Environment(\.hudFeel) private var feel
    @Environment(\.hudCoat) private var coat
    @Environment(\.hudCarried) private var carried
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.quietOffscreenRead) private var offscreen
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if carried {
            content.environment(\.hudCarried, false)
        } else {
            glass(content)
        }
    }

    @ViewBuilder private func glass(_ content: Content) -> some View {
        let outermost = !surfaced
        let solid = reduceTransparency || offscreen
        let plain = contrast == .increased
        let fade = Animation.respecting(NativeAgentMotion.crossfade, reduceMotion: reduceMotion)
        Group {
            if ink, outermost { content.hudInk() } else { content.environment(\.hudSurfaced, true) }
        }
        .background {
            ZStack {
                if outermost, drawing.shown, let feel { HUDGlassShadow(shape: shape, id: id, feel: feel, lifted: lifted, room: HUDPanel.margin, shade: coat.shade) }
                if outermost, solid {
                    shape.fill(coat.solid)
                } else {
                    shape.fill(coat.ground.opacity(outermost ? coat.opacity : HUDGlass.nestedGround))
                        .overlay(shape.fill(coat.sheen))
                }
            }
            .animation(fade, value: coat)
            .allowsHitTesting(false)
        }
        .overlay {
            ZStack {
                HUDGlassRim(shape: shape, id: id, feel: outermost && drawing.shown ? feel : nil, lifted: outermost && lifted, plain: plain, light: coat.light)
                if lifted, outermost, !plain { outline }
            }
            .animation(fade, value: coat)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var outline: some View {
        if let insettable = shape as? any InsettableShape {
            Self.outside(insettable).stroke(coat.light, lineWidth: HUDGlass.rimWidth).hudInk()
        } else {
            shape.stroke(coat.light, lineWidth: HUDGlass.rimWidth).padding(-HUDGlass.liftOutline).hudInk()
        }
    }

    private static func outside(_ shape: some InsettableShape) -> AnyShape {
        AnyShape(shape.inset(by: -HUDGlass.liftOutline))
    }
}

private struct HUDGlassRim<S: Shape>: View {
    let shape: S
    let id: UUID
    let feel: HUDGlassFeel?
    let lifted: Bool
    let plain: Bool
    let light: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let feel, feel.yielding, let frame = feel.surfaces[id] {
            let rim = breakPoint(feel.pointer, in: frame)
            line(plain ? .white : light, plain ? HUDGlass.rimContrast : HUDGlass.rimRest)
                .mask(RadialGradient(colors: [.clear, .white], center: rim, startRadius: 12, endRadius: 16))
        } else if plain {
            line(.white, HUDGlass.rimContrast)
        } else if let feel, !reduceMotion {
            HUDGlassLiveRim(shape: shape, id: id, feel: feel, lifted: lifted, light: light)
        } else {
            line(light, HUDGlass.rimRest)
        }
    }

    private func breakPoint(_ point: CGPoint, in frame: CGRect) -> UnitPoint {
        guard shape is Circle else { return HUDGlass.reach(of: point, on: frame).rim }
        let dx = point.x - frame.midX, dy = point.y - frame.midY
        let diameter = 2 * hypot(dx, dy)
        return diameter == 0 ? .top : UnitPoint(x: 0.5 + dx / diameter, y: 0.5 + dy / diameter)
    }

    private func line(_ color: Color, _ amount: Double) -> some View {
        shape.stroke(color.opacity(amount), lineWidth: HUDGlass.rimWidth)
            .clipShape(shape)
    }
}

private struct HUDGlassLiveRim<S: Shape>: View {
    let shape: S
    let id: UUID
    let feel: HUDGlassFeel
    let lifted: Bool
    let light: Color

    var body: some View {
        let depth: Double = lifted ? 1 : feel.owns && feel.under.contains(id) ? HUDGlass.hoverDepth : 0
        ZStack {
            shape.stroke(light.opacity(HUDGlass.rimRest + (HUDGlass.rimRaised - HUDGlass.rimRest) * depth), lineWidth: HUDGlass.rimWidth)
                .clipShape(shape)
                .animation(HUDGlass.rise, value: depth)
            HUDGlassHighlight(shape: shape, id: id, feel: feel, light: light)
        }
    }
}

private struct HUDGlassHighlight<S: Shape>: View {
    let shape: S
    let id: UUID
    let feel: HUDGlassFeel
    let light: Color

    var body: some View {
        let reach = HUDGlass.reach(of: feel.pointer, on: feel.surfaces[id] ?? .zero)
        let strength = feel.lit ? reach.strength : 0
        let dark = strength == 0
        shape.stroke(RadialGradient(colors: [light.opacity(HUDGlass.rimLight), light.opacity(0)],
                                    center: reach.rim, startRadius: 0, endRadius: HUDGlass.rimReach),
                     lineWidth: HUDGlass.rimWidth)
            .clipShape(shape)
            .opacity(strength)
            .animation(dark ? HUDGlass.lightOut : HUDGlass.lightIn, value: dark)
    }
}

private struct HUDGlassShadow<S: Shape>: View {
    let shape: S
    let id: UUID
    let feel: HUDGlassFeel
    let lifted: Bool
    let room: CGFloat
    let shade: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let risen = feel.owns && feel.under.contains(id)
        let base: Double = lifted ? 1 : risen ? HUDGlass.hoverDepth : 0
        let glide = NativeAgentMotion.hudGlide
        let cast = shape.fill(Color.black)
            .shadow(color: shade.opacity(HUDGlass.shadowOpacity), radius: HUDGlass.shadowRadius, y: HUDGlass.shadowDrop)
            .mask { HUDGlassOutside(shape: shape, room: room).fill(style: FillStyle(eoFill: true)) }
        Group {
            if !reduceMotion {
                cast
                    .keyframeAnimator(initialValue: 0.0, trigger: feel.setDowns) { layer, raised in
                        layer.opacity(max(base, raised))
                    } keyframes: { _ in
                        KeyframeTrack {
                            MoveKeyframe(HUDGlass.setDownDepth)
                            SpringKeyframe(0, duration: glide.settlingDuration, spring: glide)
                        }
                    }
                    .animation(HUDGlass.rise, value: base)
            } else {
                cast.opacity(base)
            }
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(HUDGlass.space)) }, action: { feel.lay(id, $0) })
        .onDisappear { feel.lay(id, nil) }
    }
}

private struct HUDGlassOutside<S: Shape>: Shape {
    let shape: S
    let room: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -room, dy: -room))
        path.addPath(shape.path(in: rect))
        return path
    }
}
