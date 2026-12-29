import AppKit
import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `AppModel+HandOver.swift` | The one arrival of what the user hands over from outside the app, once the view they chose stands: the chat that floats over their app comes up ready to type, the HUD's own or Shotgun, the thing goes into the hand of the conversation it shows, files and pictures into its tray by the tray's own rules, a picture leaving with the thing it came with when another is handed over before a word was typed, and a question into an empty field only; while no conversation could be opened all of it is held at the place that waits for one, said there with Try again, and lands in the one that opens; `showWaiting`, where a press on what waits on the user lands from the menu bar, the Dock and Shortcuts |

@MainActor
extension AppModel {
    @discardableResult
    func take(_ handed: HandOver) async -> HUDChat? {
        await viewStands()
        if activeChatSessionId.isEmpty { await loadChatState() }
        let hud = HUDController.shared
        let chat = hud.isOn ? hud.takeHandOver(avoiding: handed.subject) : nil
        let session = (hud.isOn ? nil : ShotgunController.shared.comeForward()) ?? activeChatSessionId
        let hand = hands[session], draft = composerDraft(for: session)
        let replacing = handed.thing != nil && draft.untouchedOffer != nil && !draft.dictating
        if replacing { draft.untouchedOffer?.pictures.forEach { discardAttachment($0, in: session) } }
        if let thing = handed.thing { hand.take(thing) }
        let files = handed.files.map { ChatAttachmentTypeResolver.attachLocalFile($0, to: self, sessionId: session) }
        let pictures = handed.pictures.map { ChatAttachmentTypeResolver.attachPicture($0, to: self, sessionId: session) }
        if handed.asking != nil || (handed.thing != nil && !pictures.isEmpty) {
            draft.offer(handed.asking, pictures: pictures)
        } else if replacing { draft.offer(nil) }
        if chat != nil { hud.handedOver = HUDHandOver(session: session, thing: handed.thing, files: files + pictures) }
        picture.keepWords(in: session)
        return chat
    }

    func heldForConversation(_ place: String) -> String? {
        let held = Set([place, ""]).sorted().flatMap { place in
            [hands[place].thing?.shown].compactMap { $0 } + (chatPendingAttachments[place] ?? []).map(\.name)
        }
        return held.isEmpty ? nil : held.formatted(.list(type: .and))
    }

    private func viewStands() async {
        let standing = Observations { [weak self] () -> Bool in
            guard let self else { return true }
            return preferencesAreRead
                && (HUDController.shared.isOn || facePreference(SimpleViewMode.key, as: String.self) != SimpleViewMode.hud)
        }
        for await stands in standing where stands { return }
    }

    func showWaiting() {
        waitingAsked = UUID()
        let hud = HUDController.shared
        if hud.isOn {
            NSApp.activate()
            hud.show(.presence)
        } else {
            ApplicationLifetime.shared.request(.sidebar(.chat))
        }
    }
}
