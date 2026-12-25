import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+PaneRead.swift` | pane.read: the pane's declaration as a value (what pane.show last accepted, with its revision; whether that revision drew or broke, with the cause and where to mend it; a closed one kept until closed, one that could not come back with why, or one not back since launch, from its ask, said so; no declaration needs a window) and what each view in the agent's pane holds now: a source that failed to load or play, said as the window holds it, and for each live page what it shows now as the window process holds it (the address it is on after the user's clicks, its title and the text in its viewport, from one snapshot of the page the pane was admitted with), or why it could not be read (refused, not seen, an earlier source still in the window, failed); every field and the words built from the same values through the redactor browser.read_text uses, an address's user and password dropped; marked as web content; with no window, the views are said unread beside the declaration |

extension AppToolExecutor {
    @MainActor
    func runPaneRead(input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
        let engine = NativeAgentEngine.forRoot(quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let given = JSONValue.trimmedStringOrEmpty(input["__session_id"])
        let session = given.isEmpty ? turn.session ?? "" : given
        let id = JSONValue.trimmedStringOrEmpty(input["id"])
        let declared: ConversationPanes.Declared
        do { declared = try await engine.panes.declared(session: session, id: id) } catch {
            let refusal = ConversationPanes.refusal(error)
            let message = refusal.failure.code == "no_pane" && !id.isEmpty
                ? refusal.failure.message + " A pane with a deadline or one that reads its turn's record keeps no declaration once it closes."
                : refusal.failure.message
            return Self.interactionFailure(refusal.failure.code, message,
                                           extra: ["target": .string("pane"), "verb": .string("read"), "effects": .string("none")])
        }
        var entry = declared.pane.map(ConversationPanes.entry) ?? PaneEntry(declared.id)
        entry.paneState = declared.state
        entry.revision = declared.revision
        entry.declaration = declared.declaration
        if declared.masked {
            entry.declarationMasked = true
            entry.declarationNote = "Parts of this declaration are masked, so it cannot be passed back as it is; give those parts again yourself."
        }
        func answered(_ detail: String) throws -> JSONValue {
            try entry.answer(status: "ok", ["effects": .string("none"), "detail": .string(detail)])
        }
        let named = "\u{201C}\(declared.title)\u{201D} (\(declared.id))"
        guard let pane = declared.pane else {
            entry.closedAt = declared.closed.map(LiveFaces.stamp)
            entry.fault = declared.fault
            let said: String
            if let fault = declared.fault {
                said = "The pane \(named) could not come back, so it is kept closed: \(fault) declaration is what it was last shown with; "
                    + "pane.show {view:\"face\", id} with no face tries it again, with a face or code mends it, and pane.hide {id} lets it go."
            } else if declared.state == "closed" {
                said = "The pane \(named) is closed, so it has no revision and no view to read. declaration is what it was last shown with; "
                    + "pane.show {view:\"face\", id} with no face brings it back as it was."
            } else {
                said = "The pane \(named) has not come back since the app started: it does, as it was, once its "
                    + "place in the conversation is in sight or, taken out, the HUD comes up. declaration is what it was last shown with."
            }
            return try answered(said + " Secrets in it stay masked as your trace masks arguments.")
        }
        let lead = "The pane \(named) is open at revision \(pane.showing.id) (a show of it answers with its own revision). declaration is what "
            + "pane.show last accepted for it, as given; pass it back with what you change to show it again in place. Secrets in it stay "
            + "masked as your trace masks arguments." + (ConversationPanes.brokeWords(pane).map { "\n" + $0 } ?? "")
        let pages = (pane.published?.sections ?? []).compactMap { section -> (key: String, seen: PartFace.Seen)? in
            guard let block = section.block, let seen = block.view?.seen else { return nil }
            return (block.key, seen)
        }
        guard !pages.isEmpty else {
            return try answered(lead + "\nIt shows no view, so there is no page to read; pane.look shows you it drawn.")
        }
        guard await engine.faceActs.hasRenderer, case .paneViews(let sights)? = try? await engine.faceActs.call(.readPaneViews(page: pane.key)) else {
            let unread = "No window process answered, so the pane's views could not be read."
            entry.viewsUnread = unread
            return try answered(lead + "\n" + unread)
        }
        var views: [PaneEntry.View] = []
        var words: [String] = []
        for (key, seen) in pages {
            let shown = Self.clean(seen.url ?? seen.name)
            var view = PaneEntry.View(key: key, shown: shown)
            let sight = sights.first { $0.key == key }
            let failure: String? = if let refused = seen.refused { Self.clean(refused) }
                else if let sight, sight.source != seen.url { "the window still holds an earlier source for it" }
                else if let sight { sight.failure.map(Self.clean) }
                else if seen.medium == "page" { "it is not on screen, so the window holds no page for it" }
                else { nil }
            if let failure {
                view.failure = failure
                views.append(view)
                words.append("\(key) (\(shown)): not shown, \(failure).")
                continue
            }
            guard seen.medium == "page" else {
                view.medium = seen.medium
                views.append(view)
                words.append("\(key) shows \(Self.clean(seen.said)) with nothing failed; pane.look shows it drawn.")
                continue
            }
            let url = sight?.url.map(Self.clean) ?? shown
            let title = sight?.title.map(Self.clean)
            let text = Self.clean(String((sight?.text ?? "").prefix(PaneViewSight.textLimit)))
            view.url = url
            view.title = title
            view.text = text
            views.append(view)
            words.append("\(key) is on \(url)" + (title.map { ", titled \u{201C}\($0)\u{201D}" } ?? "") + ". In view it shows:\n" + text)
        }
        entry.views = views
        return try answered(([lead, "Its views, as web content:"] + words).joined(separator: "\n"))
    }

    private static func clean(_ text: String) -> String {
        var said = text
        if var parts = URLComponents(string: text), parts.scheme != nil, parts.user != nil || parts.password != nil {
            parts.user = nil
            parts.password = nil
            said = parts.string ?? text
        }
        return NativeAppSecretRedactor.redactText(said)
    }
}
