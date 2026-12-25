import Foundation
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `WaitingPress.swift` | `WaitingPress`: a press on what the user doesn't know yet. One matter with nothing else new opens itself, and otherwise the card opens; a matter whose card stands in a conversation goes to that card, one with answers opens where it was pressed, a note with no conversation is read there, and any other goes to its own page; a press made outside the window, in the menu bar, the Dock or Shortcuts, lands the same way (`land`, `waitingLands`) on the chat's capsule, or on the HUD's card |

@MainActor @Observable final class WaitingPress {
    var shown = false
    private(set) var opened: String?
    private(set) var note: String?
    private(set) var refusal: String?

    func press(_ appModel: AppModel) {
        if shown { shown = false }
        else if let only = only(appModel) { open(only, appModel) }
        else { show(nil) }
    }

    func only(_ appModel: AppModel) -> WaitingMatter? {
        let list = appModel.waitingList
        return list.count == 1 && appModel.news == nil ? list.matters.first : nil
    }

    func land(_ appModel: AppModel) {
        appModel.waitingAsked = nil
        shown = false
        press(appModel)
    }

    func open(_ matter: WaitingMatter, _ appModel: AppModel) {
        guard matter.session != nil || matter.actions.isEmpty, let link = matter.open else { return show(matter.id) }
        follow(link, from: matter, appModel)
    }

    func follow(_ link: String, from matter: WaitingMatter?, _ appModel: AppModel) {
        Task {
            var card: WorkOverviewReference?
            do {
                _ = try await MacFaceLinks.follow(link, appModel: appModel) { card = $0 }
                if let card { show(matter?.id, note: matter == nil ? card.id : nil) } else { shown = false }
            } catch { show(matter?.id, refusal: error.localizedDescription) }
        }
    }

    func show(_ matter: String?, note: String? = nil, refusal: String? = nil) {
        opened = matter
        self.note = note
        self.refusal = refusal
        shown = true
    }
}

private struct WaitingLanding: ViewModifier {
    let press: WaitingPress
    let shown: Bool
    @Environment(AppModel.self) private var appModel

    func body(content: Content) -> some View {
        content.onChange(of: shown && appModel.waitingList.isRead ? appModel.waitingAsked : nil, initial: true) { _, asked in
            if asked != nil { press.land(appModel) }
        }
    }
}

extension View {
    func waitingLands(on press: WaitingPress, when shown: Bool) -> some View { modifier(WaitingLanding(press: press, shown: shown)) }
}
