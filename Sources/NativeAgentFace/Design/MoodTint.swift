import Foundation
import AppKit
import SwiftUI
import NativeAgentShared
// Blueprint: | `MoodTint.swift` | Feed warmth drives local display damping; window visibility owns the animation timer |

@MainActor
@Observable
final class MoodTintWeather {
    static let shared = MoodTintWeather()
    static let cap: Double = 0.10
    static let hue = Color(red: 1.0, green: 0.84, blue: 0.66)
    static let timeConstantHours: Double = 4
    static let sampleSeconds: TimeInterval = 300
    private static let levelKey = "uiMoodTintLevel"
    private(set) var level: Double
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var updatedAtUptime: TimeInterval
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var target: Double?
    @ObservationIgnored private var consumers: Set<UUID> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.double(forKey: Self.levelKey)
        level = saved.isFinite ? min(1, max(0, saved)) : 0
        updatedAtUptime = Self.uptime()
    }

    static func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    func setConsumer(_ id: UUID, enabled: Bool) {
        let wasVisible = !consumers.isEmpty
        if enabled { consumers.insert(id) } else { consumers.remove(id) }
        if !wasVisible, !consumers.isEmpty { updatedAtUptime = Self.uptime() }
        updateTimer()
    }

    func receive(_ warmth: Double?) {
        advance()
        target = warmth.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        updatedAtUptime = Self.uptime()
        updateTimer()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func advance(uptime now: TimeInterval = MoodTintWeather.uptime()) {
        guard !consumers.isEmpty, let target else { return }
        let elapsedHours = max(0, now - updatedAtUptime) / 3600
        let next = Self.damped(previous: level, reading: target, elapsedHours: elapsedHours)
        updatedAtUptime = now
        if next != level {
            level = next
            defaults.set(next, forKey: Self.levelKey)
        }
        updateTimer()
    }

    private func updateTimer() {
        guard !consumers.isEmpty, let target, level != target else { stop(); return }
        guard timer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: Self.sampleSeconds, repeats: true) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in self?.advance() }
        }
        timer.tolerance = Self.sampleSeconds / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    static func damped(previous: Double, reading: Double, elapsedHours: Double) -> Double {
        let alpha = 1 - exp(-max(0, elapsedHours) / timeConstantHours)
        return min(1, max(0, previous + (reading - previous) * alpha))
    }
}


enum MoodTintSpace {
    static let name = "moodTint.window"
}

@MainActor
@Observable
final class MoodTintProse {
    var rect: CGRect?
}

extension EnvironmentValues {
    @Entry var moodTintActive = false
    @Entry var moodTintProse: MoodTintProse? = nil
}

extension View {
    func moodTintWindow() -> some View { modifier(MoodTintWindowPass()) }

    func moodTintProseGuard(columnWidth: CGFloat, visible: Bool) -> some View {
        modifier(MoodTintProseGuard(columnWidth: columnWidth, visible: visible))
    }

}

private struct MoodTintProseGuard: ViewModifier {
    @Environment(\.moodTintActive) private var moodTintActive
    @Environment(\.moodTintProse) private var prose
    @State private var held: CGRect?
    let columnWidth: CGFloat
    let visible: Bool

    func body(content: Content) -> some View {
        let shown = visible && moodTintActive
        let columnWidth = columnWidth
        content
            .onGeometryChange(for: CGRect.self) { geometry in
                let frame = geometry.frame(in: .named(MoodTintSpace.name))
                let insets = geometry.safeAreaInsets
                let width = min(columnWidth, frame.width)
                return CGRect(
                    x: (frame.midX - width / 2 - 24).rounded(),
                    y: (frame.minY + insets.top).rounded(),
                    width: (width + 48).rounded(),
                    height: max(0, frame.height - insets.top - insets.bottom).rounded()
                )
            } action: { rect in
                held = rect
                if shown { prose?.rect = rect }
            }
            .onChange(of: shown, initial: true) { _, shown in prose?.rect = shown ? held : nil }
            .onDisappear { prose?.rect = nil }
    }
}

private struct MoodTintWindowPass: ViewModifier {
    @FacePreference("uiMoodTint") private var enabled = true
    @Environment(AppModel.self) private var appModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var prose = MoodTintProse()
    @State private var consumer = UUID()
    @State private var shown = false

    func body(content: Content) -> some View {
        let samples = enabled && scheme == .dark && !reduceTransparency && contrast != .increased
        let level = samples ? MoodTintWeather.shared.level : 0
        content
            .environment(\.moodTintActive, level > 0)
            .environment(\.moodTintProse, prose)
            .coordinateSpace(.named(MoodTintSpace.name))
            .overlay {
                if level > 0 { MoodTintVeil(prose: prose, level: level) }
            }
            .background { FaceWindowWatch(shown: $shown).allowsHitTesting(false) }
            .onChange(of: samples && shown, initial: true) { _, active in
                MoodTintWeather.shared.setConsumer(consumer, enabled: active)
            }
            .onDisappear { MoodTintWeather.shared.setConsumer(consumer, enabled: false) }
            .faceObservation(.key(.mood))
            .onChange(of: appModel.face.slot(.mood).select("warmth", as: MoodFace.self) { face -> Double? in
                guard case .ready? = face?.state else { return nil }
                return face?.warmth
            }, initial: true) { _, warmth in MoodTintWeather.shared.receive(warmth) }
    }
}

private struct MoodTintVeil: View {
    let prose: MoodTintProse
    let level: Double

    var body: some View {
        MoodTintWeather.hue
            .opacity(MoodTintWeather.cap * level)
            .mask { mask(prose: prose.rect) }
            .blendMode(.color)
            .allowsHitTesting(false)
            .ignoresSafeArea()
    }

    private func mask(prose: CGRect?) -> some View {
        Rectangle()
            .fill(.white)
            .overlay(alignment: .topLeading) {
                if let prose, prose.width > 0, prose.height > 0 {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(.white)
                        .frame(width: prose.width, height: prose.height)
                        .blur(radius: 26)
                        .offset(x: prose.minX, y: prose.minY)
                        .blendMode(.destinationOut)
                }
            }
            .compositingGroup()
            .ignoresSafeArea()
    }
}
