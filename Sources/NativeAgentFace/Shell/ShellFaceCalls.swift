import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellFaceCalls.swift` | Scene, Desk, Work pane (in the HUD, Make and Sense on its own glass; refused where nothing would show it) and clipboard reverse presentations |

@MainActor enum ShellFaceCalls {
    static func showTable(_ appModel: AppModel, elements: [String]? = nil, version: String? = nil) {
        appModel.tableFocus = version.map { (id: UUID(), elements: elements, version: $0) }
        TrustFaceWindows.show("table", title: "The table", frame: ("TableWindow", TableBoardTools.windowMinimumSize),
            content: FacePageView(page: "desk", only: "piece:" + BoardDocument.tableRef)
                .environment(appModel).macFaceStyle())
    }

    static func install(on router: FaceCallRouter, appModel: AppModel) {
        router.register({ call in
            switch call {
            case .copyText(let text):
                guard MacClipboard.copy(text) else {
                    throw PartCallError(code: "clipboard_unavailable", message: MacClipboard.copyFailure)
                }
                return .acknowledged
            case .navigate(let request): return try await ApplicationLifetime.shared.navigate(request)
            case .readScene: return .scene(try ApplicationLifetime.shared.sceneReport())
            case .desk(let request):
                _ = try await DeskWindowPresentation.shared.present(request, appModel: appModel)
                return .acknowledged
            case .showWorkPane(let name, let reference, let turn):
                if name == "table" {
                    showTable(appModel)
                    return .acknowledged
                }
                let tab: WorkPaneTab
                switch name {
                case "steps": tab = .steps
                case "screen": tab = .screen
                case "make": tab = .make(ref: reference)
                case "sense": tab = .sense
                default: throw PartCallError(code: "work_tab_invalid", message: "The Work pane has no tab named " + name + ".")
                }
                guard !WorkPaneState.shared.userClosed(turnID: turn) else {
                    return .refused(.init(code: "work_pane_closed", message: "The user closed the Work pane for this turn.",
                                          cause: nil, effects: .none))
                }
                let hud = HUDController.shared.isOn
                let mode = appModel.facePreference(SimpleViewMode.key, as: String.self) ?? ""
                if hud ? tab == .steps || tab == .screen : [SimpleViewMode.simple, SimpleViewMode.hud, SimpleViewMode.agent].contains(mode) {
                    let words: String = hud
                        ? "The HUD has no \(name) pane, so nothing would show. In the HUD, pane.show shows make, table or face."
                        : "This view draws no Work pane, so \(name) would not show. pane.show view:\"table\" opens the table in its own window; "
                            + "the Work pane shows once the user switches to Advanced."
                    return .refused(.init(code: "work_pane_unhosted", message: words, cause: nil, effects: .none))
                }
                WorkPaneState.shared.agentShow(tab)
                HUDController.shared.showWork(tab)
                return .workPane(WorkPaneState.shared.snapshot(appModel: appModel))
            case .hideWorkPane:
                WorkPaneState.shared.agentHide()
                HUDController.shared.closeWork()
                return .workPane(WorkPaneState.shared.snapshot(appModel: appModel))
            case .readWorkPane:
                return .workPane(WorkPaneState.shared.snapshot(appModel: appModel))
            case .setHUD(let chatFolded, let locked):
                return setHUD(chatFolded: chatFolded, locked: locked, appModel: appModel)
            default: return nil
            }
        }, disconnect: { DeskWindowPresentation.shared.disconnect() })
    }

    private static func setHUD(chatFolded: Bool?, locked: Bool?, appModel: AppModel) -> FaceReply {
        let hud = HUDController.shared
        guard let mode = appModel.facePreference(SimpleViewMode.key, as: String.self),
              SimpleViewMode.choices.contains(mode) else {
            return .refused(.init(code: "view_unavailable", message: "The window's view mode is unavailable.",
                                  cause: nil, effects: .none))
        }
        guard mode == SimpleViewMode.hud else {
            return .refused(.init(code: "hud_mode_required", message: "The window is in \(mode.capitalized) view. Switch to HUD to set its chat or layout lock.",
                                  cause: nil, effects: .none, fields: ["mode": mode]))
        }
        guard hud.isOn else {
            return .refused(.init(code: "hud_not_ready", message: "The window is set to HUD view and the HUD is still opening.",
                                  cause: nil, effects: .none, fields: ["mode": mode]))
        }
        let wasFolded = hud.chatFolded
        let wasLocked = HUDMotion.locked
        if let chatFolded {
            if chatFolded { hud.fold() }
            else { hud.unfold(focus: false) }
        }
        if let locked, locked != HUDMotion.locked { hud.toggleLock() }
        return .hudState(chatFolded: hud.chatFolded, locked: HUDMotion.locked,
                         changed: wasFolded != hud.chatFolded || wasLocked != HUDMotion.locked, room: hud.room())
    }
}
