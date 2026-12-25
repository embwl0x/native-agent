import AppKit
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellFaceCalls.swift` | Scene, Desk, Work pane (in the HUD, Make and Sense on its own glass; refused where nothing would show it; a made piece answered once the open piece says what stands there) and clipboard reverse presentations |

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
                _ = try DeskWindowPresentation.shared.present(request)
                return .acknowledged
            case .showWorkPane(let name, let reference, let asked, let turn):
                if name == "table" {
                    showTable(appModel)
                    let visible = ApplicationLifetime.inView(TrustFaceWindows.controllers["table"]?.window)
                    return .workPane(.init(isVisible: visible, tab: name, reference: nil))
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
                let piece = tab.kind == .make ? reference : nil
                if let piece { WorkPaneState.shared.pickMade(piece, asked?.version) }
                WorkPaneState.shared.agentShow(tab)
                HUDController.shared.showWork(tab)
                if hud, let panel = HUDController.shared.panels[.work] {
                    await HUDMotion.arrival(panel)?.park()
                    try Task.checkCancellation()
                }
                var shown = WorkPaneState.shared.snapshot(appModel: appModel)
                if hud {
                    shown.isVisible = HUDController.shared.work == tab && HUDController.shared.inView(.work)
                } else {
                    shown.isVisible = shown.isVisible && WorkPaneState.visibleChat(appModel)
                }
                if let piece {
                    shown.made = try await WorkPaneState.shared.settledMade(piece, appModel: appModel)
                }
                return .workPane(shown)
            case .hideWorkPane:
                WorkPaneState.shared.agentHide()
                HUDController.shared.closeWork()
                return .workPane(WorkPaneState.shared.snapshot(appModel: appModel))
            case .readWorkPane:
                return .workPane(WorkPaneState.shared.snapshot(appModel: appModel))
            case .setHUD(let chat, let locked):
                return setHUD(chat: chat, locked: locked, appModel: appModel)
            case .summon: return .summoned(HUDController.shared.summon())
            default: return nil
            }
        }, disconnect: { DeskWindowPresentation.shared.disconnect() })
    }

    private static func setHUD(chat: HUDChat?, locked: Bool?, appModel: AppModel) -> FaceReply {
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
        let before = hud.chat
        let wasLocked = HUDMotion.locked
        let turnsChat = chat != nil && chat != before, turnsLock = locked != nil && locked != wasLocked
        guard !hud.visiblePanels.contains(where: { $0.inHand && (turnsLock || turnsChat && $0.pane == .chat) }) else {
            return .refused(.init(code: "pane_in_hand", message: "Nothing changed: the user is moving or sizing a pane right now. Ask again when they let go.",
                                  cause: nil, effects: .none))
        }
        if let chat { hud.setChat(chat) }
        if let locked, locked != HUDMotion.locked { hud.toggleLock() }
        return .hudState(chat: hud.chat, locked: HUDMotion.locked,
                         changed: before != hud.chat || wasLocked != HUDMotion.locked, room: hud.room())
    }
}
