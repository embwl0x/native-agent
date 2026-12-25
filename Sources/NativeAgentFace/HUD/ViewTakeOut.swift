import AppKit
import NativeAgentShared
// Blueprint: | `ViewTakeOut.swift` | `ViewTakeOut`: the user taking a view out of its conversation and putting it back: in the HUD onto the desktop, from its words (dragged by its title, `ViewCarry`); in the window into the Work pane's Pane tab, which only Advanced view draws; each the pane's own Take out or Close lever, its window opened once the body has taken it out |

@MainActor
enum ViewTakeOut {
    static func hasPlace(_ appModel: AppModel) -> Bool {
        HUDController.shared.isOn || appModel.facePreference(SimpleViewMode.key, as: String.self) == SimpleViewMode.advanced
    }

    static func take(_ page: String, levers: ViewLevers, appModel: AppModel) {
        guard let parts = PageFaceKey.paneParts(page) else { return }
        Task {
            guard await act(levers.out, on: page, levers: levers, appModel: appModel) else { return }
            WorkPaneState.shared.hold(parts.id, in: parts.session)
            if HUDController.shared.isOn { _ = await HUDController.shared.framePane(ask(parts)) }
            else if appModel.activeChatSessionId == parts.session { WorkPaneState.shared.userShow(.pane) }
        }
    }

    static func putBack(_ page: String, levers: ViewLevers, appModel: AppModel) {
        Task { _ = await act(levers.close, on: page, levers: levers, appModel: appModel) }
    }

    static func ask(_ parts: (session: String, id: String)) -> PaneRoom.Ask {
        PaneRoom.Ask(session: parts.session, id: parts.id, turn: nil, close: false, place: nil, x: nil, y: nil, width: nil, height: nil,
                     host: HUDController.shared.isOn ? .desktop : .work)
    }

    static func act(_ action: PartFace.Action?, on page: String, levers: ViewLevers, appModel: AppModel) async -> Bool {
        guard let action, let call = action.call else { return false }
        let submission = FaceActSubmission(id: UUID(), row: levers.item.row, action: action.id, value: nil, expectedCall: call)
        let outcome = await appModel.pageDoor(page: page, open: { _ in }).act(submission)
        if let failure = outcome.failure { appModel.setFailureStatus(failure, action: action.label.lowercased()) }
        return outcome.accepted && outcome.failure == nil
    }
}
