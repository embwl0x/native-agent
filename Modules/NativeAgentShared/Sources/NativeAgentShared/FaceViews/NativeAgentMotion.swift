import QuartzCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Blueprint: | `NativeAgentMotion.swift` | `NativeAgentMotion`: the one owner of how a change feels, for the Mac window, the shared faces and the phone. The table (`feel`): what happened to a thing (`Change`: arrived, moved, changed, asked, kept, refused, left) and whose doing it was (`Doer`) give its spring and its tick on the phone, and `show` makes a change with both, so a view says what happened and never picks an animation; the named durations, loop periods, curves and springs (the thinking glow, the mark as it hears, and every HUD pane, its arrival, fold and lift, read their own here), the transitions (what arrives lands on a soft spring, a small thing or a confirmation pops), the press every button gives by (`gives`); room in the transcript opens and closes on one frame-stepped ease (`eased`); under Reduce Motion every curve asked for through `respecting` is `StillFade`, which eases ink and opacity and puts every place, size and turn where it ends at once |

public enum NativeAgentMotion {
    public enum Change: String, Sendable, CaseIterable { case arrived, moved, changed, asked, kept, refused, left }
    public enum Doer: Sendable { case user, world }

    public struct Feel: Sendable {
        public let spring: Spring
        public let tick: NativeAgentTick?
        public var curve: Animation { .spring(spring) }
    }

    public static let quickDuration = 0.12
    public static let arrivalDuration = 0.18
    public static let settleDuration = 0.2
    public static let standardDuration = 0.28
    public static let windowFadeDuration = 0.3
    public static let springDuration = 0.35
    public static let glowFadeDuration = 0.4
    public static let pulseDuration = 0.45
    public static let dimDuration = 1.4

    public static let springDamping = 0.7
    public static let popResponse = 0.32
    public static let popDamping = 0.56
    public static let pressResponse = 0.24
    public static let pressDamping = 0.6
    public static let arrivalScale: CGFloat = 0.96
    public static let popScale: CGFloat = 0.8
    public static let markScale: CGFloat = 0.4
    public static let pressScale: CGFloat = 0.96
    public static let pressScaleGlyph: CGFloat = 0.88
    public static let pressScaleRow: CGFloat = 0.985

    public static let hudSnap = Spring(response: 0.4, dampingRatio: 0.7)
    public static let hudGlide = Spring.smooth(duration: springDuration)
    public static let hudArrival = Spring(response: 0.38, dampingRatio: 0.62)
    public static let hudArrivalScale: CGFloat = 0.92
    public static let hudCardScale: CGFloat = 0.3
    public static let hudLiftScale: CGFloat = 1.03

    public static let hearing = Spring(response: popResponse, dampingRatio: popDamping)
    public static let hearingKick = 3.8

    public static let glowRimPeriod = 2.6
    public static let glowShimmerSlide = 3.0

    private static let near = Spring.smooth(duration: springDuration)
    private static let far = Spring.smooth(duration: pulseDuration)

    public static func feel(_ change: Change, by doer: Doer = .user) -> Feel {
        guard doer == .user else { return Feel(spring: far, tick: nil) }
        return switch change {
        case .arrived, .moved, .changed, .left: Feel(spring: near, tick: nil)
        case .asked: Feel(spring: near, tick: .light)
        case .kept: Feel(spring: near, tick: .firm)
        case .refused: Feel(spring: near, tick: .refused)
        }
    }

    @MainActor public static func show(_ change: Change, by doer: Doer = .user, _ act: () -> Void, settled: (@MainActor () -> Void)? = nil) {
        let feel = feel(change, by: doer)
        feel.tick?.play()
        let curve = Animation.respecting(feel.curve, reduceMotion: reducesMotion)
        guard let settled else { return withAnimation(curve, act) }
        withAnimation(curve, completionCriteria: .removed, act) { MainActor.assumeIsolated { settled() } }
    }

    @MainActor public static var reducesMotion: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        unsafe UIAccessibility.isReduceMotionEnabled
        #endif
    }

    public static let quickCurve = Animation.easeOut(duration: quickDuration)
    public static let crossfade = Animation.easeOut(duration: standardDuration)
    public static let dimCurve = Animation.easeIn(duration: dimDuration)
    public static let springCurve = Animation.spring(response: springDuration, dampingFraction: springDamping)
    public static let popCurve = Animation.spring(response: popResponse, dampingFraction: popDamping)
    public static let pressCurve = Animation.spring(response: pressResponse, dampingFraction: pressDamping)
    public static let glideCurve = Animation.spring(near)
    @MainActor public static var standard: Animation? { Animation.respecting(crossfade, reduceMotion: reducesMotion) }
    @MainActor public static var quick: Animation? { Animation.respecting(quickCurve, reduceMotion: reducesMotion) }
    @MainActor public static var spring: Animation? { Animation.respecting(springCurve, reduceMotion: reducesMotion) }
    @MainActor public static var glide: Animation? { Animation.respecting(glideCurve, reduceMotion: reducesMotion) }
    public static let liftCurve = Animation.easeOut(duration: arrivalDuration)
    public static let pulseCurve = Animation.easeOut(duration: pulseDuration)
    public static let glowFadeCurve = Animation.easeInOut(duration: glowFadeDuration)
    public static let scrollJump = Animation.snappy
    public static let breatheDuration = standardDuration * 5
    public static let beckon = Animation.easeInOut(duration: breatheDuration / 2).repeatForever()

    public static func eased(since start: CFTimeInterval) -> CGFloat {
        let elapsed = min(1, max(0, (CACurrentMediaTime() - start) / standardDuration))
        return CGFloat(elapsed * elapsed * (3 - 2 * elapsed))
    }

    public static var fade: AnyTransition { unsafe (.opacity.animation(crossfade)) }

    public static var fadeIn: AnyTransition { .asymmetric(insertion: fade, removal: .identity) }

    @MainActor public static func reveal(reduceMotion: Bool? = nil, anchor: UnitPoint = .top) -> AnyTransition {
        unsafe reduceMotion ?? reducesMotion ? fade : .opacity.combined(with: .scale(scale: arrivalScale, anchor: anchor))
            .animation(springCurve)
    }

    @MainActor public static func pop(reduceMotion: Bool? = nil, anchor: UnitPoint = .center, from scale: CGFloat = popScale) -> AnyTransition {
        unsafe reduceMotion ?? reducesMotion ? fade : .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: scale, anchor: anchor)).animation(popCurve),
            removal: .opacity.combined(with: .scale(scale: arrivalScale, anchor: anchor)).animation(quickCurve))
    }
}

public extension Animation {
    static func respecting(_ animation: Animation?, reduceMotion: Bool) -> Animation? {
        reduceMotion ? animation.map { _ in Animation(StillFade()) } : animation
    }
}

private struct StillFade: CustomAnimation {
    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        guard time < NativeAgentMotion.standardDuration,
              V.self == Double.self || V.self == Float.self || V.self == Color.Resolved.AnimatableData.self else { return nil }
        let left = 1 - time / NativeAgentMotion.standardDuration
        return value.scaled(by: 1 - left * left)
    }
}

private struct MotionArrival: ViewModifier {
    let scale: CGFloat
    let curve: Animation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(settled || reduceMotion ? 1 : scale)
            .opacity(settled ? 1 : 0)
            .task {
                guard !settled else { return }
                withAnimation(reduceMotion ? NativeAgentMotion.crossfade : curve) { settled = true }
            }
    }
}

private struct PressGive: ViewModifier {
    let pressed: Bool
    let scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed && !reduceMotion ? scale : 1)
            .animation(Animation.respecting(NativeAgentMotion.pressCurve, reduceMotion: reduceMotion), value: pressed)
    }
}

public extension View {
    func motionArrival(from scale: CGFloat = NativeAgentMotion.arrivalScale,
                       curve: Animation = NativeAgentMotion.springCurve) -> some View {
        modifier(MotionArrival(scale: scale, curve: curve))
    }

    func gives(_ pressed: Bool, to scale: CGFloat = NativeAgentMotion.pressScale) -> some View {
        modifier(PressGive(pressed: pressed, scale: scale))
    }
}
