import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `NativeAgentMotion.swift` | `NativeAgentMotion`: shared transitions and named durations, loop periods, curves and springs (the thinking glow reads its own here); Reduce Motion stops layout, retains fades |

enum NativeAgentMotion {
    static let quickDuration = 0.12
    static let arrivalDuration = 0.18
    static let settleDuration = 0.2
    static let pointerMoveDuration = 0.25
    static let standardDuration = 0.28
    static let windowFadeDuration = 0.3
    static let springDuration = 0.35
    static let glowFadeDuration = 0.4
    static let pulseDuration = 0.45

    static let springDamping = 0.88
    static let settleSpringResponse = 0.4
    static let settleSpringDamping = 0.7

    static let sweepPeriod = 1.6
    static let shimmerTextPeriod = 2.0
    static let glowRimPeriod = 2.6
    static let orbBreathePeriod = 2.8
    static let glowShimmerSlide = 3.0

    static var reducesMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static let quickCurve = Animation.easeOut(duration: quickDuration)
    static let crossfade = Animation.easeOut(duration: standardDuration)
    static var standard: Animation? { Animation.respecting(crossfade, reduceMotion: reducesMotion) }
    static var quick: Animation? {
        Animation.respecting(quickCurve, reduceMotion: reducesMotion)
    }
    static var spring: Animation? {
        Animation.respecting(.spring(response: springDuration, dampingFraction: springDamping), reduceMotion: reducesMotion)
    }
    static var glide: Animation? {
        Animation.respecting(.smooth(duration: springDuration), reduceMotion: reducesMotion)
    }
    static let arrivalCurve = Animation.timingCurve(0.22, 1, 0.36, 1, duration: arrivalDuration)
    static let liftCurve = Animation.easeOut(duration: arrivalDuration)
    static let pulseCurve = Animation.easeOut(duration: pulseDuration)
    static let glowFadeCurve = Animation.easeInOut(duration: glowFadeDuration)
    static let settleSpring = Spring(response: settleSpringResponse, dampingRatio: settleSpringDamping)
    static let scrollJump = Animation.snappy
    static let breatheDuration = standardDuration * 5
    static func loopPhase(at date: Date, period: TimeInterval) -> CGFloat {
        CGFloat(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period)
    }

    static var fade: AnyTransition { .opacity.animation(crossfade) }


    static var fadeIn: AnyTransition { .asymmetric(insertion: fade, removal: .identity) }


    static func reveal(reduceMotion: Bool = reducesMotion, anchor: UnitPoint = .top) -> AnyTransition {
        reduceMotion ? fade : .opacity.combined(with: .scale(scale: 0.97, anchor: anchor))
            .animation(spring)
    }

}

private struct MotionArrival: ViewModifier {
    @State private var settled = false

    func body(content: Content) -> some View {
        content
            .opacity(settled ? 1 : 0)
            .task {
                guard !settled else { return }
                withAnimation(NativeAgentMotion.crossfade) { settled = true }
            }
    }
}

extension View {
    func motionArrival() -> some View {
        modifier(MotionArrival())
    }
}
