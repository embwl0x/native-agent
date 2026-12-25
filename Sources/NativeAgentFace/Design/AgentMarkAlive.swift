import AppKit
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `AgentMarkAlive.swift` | `AgentMarkAlive`: the agent's one living mark, the same everywhere it appears; eases between states and gives at each key and with the voice of the draft it hears, moving only while its window shows; `AgentMarkWindowWatch` reports a view's `WindowPresence` (window ordered in, and seen: ordered in and not occluded) |

struct AgentMarkAlive: View {
    private let fixed: AgentActivity.Kind?
    private let session: String?
    private let animates: Bool
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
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
            let session = session ?? appModel.activeChatSessionId, activity = appModel.agentActivity(for: session)
            let draft = appModel.composerDraft(for: session)
            TimelineView(activity.schedule) { context in
                mark(activity.kind(at: context.date), beat: draft.isHeard ? draft.editedAt : nil, voice: draft.voiceInput.loudness)
            }
        }
    }

    private func mark(_ state: AgentActivity.Kind, beat: Date? = nil, voice: Double = 0) -> some View {
        var target = AgentMarkUniforms(state)
        if state == .hearing, appModel.waitingOnPerson == true { target.waiting = 1 }
        return AgentMarkLight(target: target, ink: ink, beat: beat, voice: voice, moves: animates && visible && !reduceMotion, fades: reduceMotion)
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
