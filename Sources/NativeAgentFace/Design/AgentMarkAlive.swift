import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `AgentMarkAlive.swift` | `AgentMarkAlive`: the agent's one living mark, the same everywhere it appears; eases between states and gives at each key and with the voice of the draft it hears, moving only while its window and pane show |

struct AgentMarkAlive: View {
    private let fixed: AgentActivity.Kind?
    private let session: String?
    private let animates: Bool
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.faceDrawing) private var drawing
    @Environment(\.hudPane) private var pane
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
        if !drawing.shown {
            Color.clear
        } else if let fixed {
            mark(fixed)
        } else {
            let session = session ?? appModel.activeChatSessionId, activity = appModel.agentActivity(for: session)
            let draft = appModel.composerDraft(for: session)
            mark(activity.kind, beat: draft.isHeard ? draft.editedAt : nil, voice: draft.voiceInput.loudness)
        }
    }

    private func mark(_ state: AgentActivity.Kind, beat: Date? = nil, voice: Double = 0) -> some View {
        var target = AgentMarkUniforms(state)
        if state == .hearing, appModel.waitingOnPerson == true { target.waiting = 1 }
        return AgentMarkLight(target: target, ink: ink, beat: beat, voice: voice, moves: animates && (pane != nil || visible) && !reduceMotion, fades: reduceMotion)
            .background { if pane == nil { FaceWindowWatch(shown: $visible) } }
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
