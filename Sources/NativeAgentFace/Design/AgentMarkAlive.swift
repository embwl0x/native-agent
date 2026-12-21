import AppKit
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `AgentMarkAlive.swift` | `AgentMarkAlive`: the agent's one living mark, the same everywhere it appears; eases between states and draws only while it moves and its window shows; `AgentMarkWindowWatch` reports a view's `WindowPresence` (window ordered in, and seen: ordered in and not occluded) |

struct AgentMarkAlive: View {
    private let fixed: AgentActivity.Kind?
    private let session: String?
    private let animates: Bool
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var clock = AgentMarkClock()
    @State private var settled: AgentMarkUniforms?
    @State private var visible = false

    init(state: AgentActivity.Kind, animates: Bool = true) {
        fixed = state
        session = nil
        self.animates = animates
    }

    init(session: String? = nil, animates: Bool = true) {
        fixed = nil
        self.session = session
        self.animates = animates
    }

    var body: some View {
        if let fixed {
            mark(fixed)
        } else {
            let activity = appModel.agentActivity(for: session ?? appModel.activeChatSessionId)
            TimelineView(activity.schedule) { context in
                mark(activity.kind(at: context.date))
            }
        }
    }

    private func mark(_ state: AgentActivity.Kind) -> some View {
        let target = AgentMarkUniforms(state)
        let ink = self.ink
        return Group {
            if reduceMotion {
                Canvas { context, size in
                    AgentMarkField.draw(target, AgentMarkField.Phases(), ink, in: &context, size: size)
                }
                .id(state)
                .transition(.opacity)
            } else {
                TimelineView(.animation(minimumInterval: AgentMarkField.frameInterval, paused: !animates || !visible || settled == target)) { timeline in
                    let frame = clock.advance(to: timeline.date, toward: target)
                    let uniforms = frame.uniforms
                    let phases = frame.phases
                    Canvas(rendersAsynchronously: true) { @Sendable context, size in
                        AgentMarkField.draw(uniforms, phases, ink, in: &context, size: size)
                    }
                    .onChange(of: target.isStill && frame.uniforms == target, initial: true) { _, rested in
                        settled = rested ? target : nil
                    }
                }
            }
        }
        .animation(reduceMotion ? NativeAgentMotion.crossfade : nil, value: state)
        .background { AgentMarkWindowWatch { visible = $0.seen } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var ink: AgentMarkField.Ink {
        let raw = appModel.face.slot(.settings).select("agentMark.haze", as: SettingsFace.self) {
            $0?.preferences[HazeColor.key]?.stringValue
        }
        return AgentMarkField.Ink(haze: raw.map(HazeColor.init(stored:)), plain: reduceTransparency, bold: contrast == .increased)
    }
}

@MainActor
private final class AgentMarkClock {
    private var current: AgentMarkUniforms?
    private var last: Date?
    private var phases = AgentMarkField.Phases()

    func advance(to date: Date, toward target: AgentMarkUniforms) -> (uniforms: AgentMarkUniforms, phases: AgentMarkField.Phases) {
        guard let from = current, let previous = last else {
            current = target
            last = date
            return (target, phases)
        }
        let dt = min(max(date.timeIntervalSince(previous), 0), AgentMarkField.maxStep)
        last = date
        let duration = target.isStill ? AgentMarkField.settleDuration : AgentMarkField.wakeDuration
        let amount = dt > 0 ? 1 - exp(-3 * dt / duration) : 0
        let next = from.approaching(target, by: amount, snap: AgentMarkField.snap)
        current = next
        phases.advance(by: dt, under: next)
        return (next, phases)
    }
}

struct WindowPresence: Equatable {
    var ordered = false
    var seen = false
}

struct AgentMarkWindowWatch: NSViewRepresentable {
    let changed: (WindowPresence) -> Void

    func makeNSView(context: Context) -> Watch { Watch(changed: changed) }
    func updateNSView(_ view: Watch, context: Context) { view.changed = changed }
    static func dismantleNSView(_ view: Watch, coordinator: ()) { view.stop() }

    final class Watch: NSView {
        var changed: (WindowPresence) -> Void
        private var observer: NSObjectProtocol?

        init(changed: @escaping (WindowPresence) -> Void) {
            self.changed = changed
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            if let window {
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.report() }
                }
            }
            Task { @MainActor [weak self] in self?.report() }
        }

        func stop() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }

        private func report() {
            let ordered = window?.isVisible == true
            changed(WindowPresence(ordered: ordered, seen: ordered && window?.occlusionState.contains(.visible) == true))
        }
    }
}
