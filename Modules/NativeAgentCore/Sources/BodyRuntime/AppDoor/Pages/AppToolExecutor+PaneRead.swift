import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+PaneRead.swift` | pane.read: the pane's declaration as a value (what pane.show last accepted, with its revision; a closed one kept until closed, or one not back since launch, from its ask, said so; no declaration needs a window) and what each view in the agent's pane holds now: a source that failed to load or play, said as the window holds it, and for each live page what it shows now as the window process holds it (the address it is on after the user's clicks, its title and the text in its viewport, from one snapshot of the page the pane was admitted with), or why it could not be read (refused, not seen, an earlier source still in the window, failed); every field and the words built from the same values through the redactor browser.read_text uses, an address's user and password dropped; marked as web content; with no window, the views are said unread beside the declaration |

extension AppToolExecutor {
    @MainActor
    func runPaneRead(input: [String: JSONValue], turn: Turn) async -> JSONValue {
        let engine = NativeAgentEngine.forRoot(quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let given = JSONValue.trimmedStringOrEmpty(input["__session_id"])
        let session = given.isEmpty ? turn.session ?? "" : given
        let id = JSONValue.trimmedStringOrEmpty(input["id"])
        var fields: [String: JSONValue] = ["target": .string("pane"), "verb": .string("read"), "effects": .string("none")]
        let declared: ConversationPanes.Declared
        do { declared = try await engine.panes.declared(session: session, id: id) } catch {
            let refusal = ConversationPanes.refusal(error)
            let message = refusal.failure.code == "no_pane" && !id.isEmpty
                ? refusal.failure.message + " A pane shown until:\"turn\" or until a time keeps no declaration once it closes."
                : refusal.failure.message
            return Self.interactionFailure(refusal.failure.code, message, extra: fields)
        }
        fields["pane"] = .string(declared.id)
        fields["pane_state"] = .string(declared.state)
        fields["declaration"] = declared.declaration
        fields["declaration_has_more"] = .bool(false)
        if declared.masked {
            fields["declaration_masked"] = .bool(true)
            fields["declaration_note"] = .string("Parts of this declaration are masked, so it cannot be passed back as it is; give those parts again yourself.")
        }
        fields["revision"] = declared.revision.map(JSONValue.string) ?? .null
        let named = "\u{201C}\(declared.title)\u{201D} (\(declared.id))"
        guard let pane = declared.pane else {
            fields["status"] = .string("ok")
            fields["views"] = .array([])
            if let closed = declared.closed { fields["closed_at"] = .string(LiveFaces.stamp(closed)) }
            fields["detail"] = .string((declared.state == "closed"
                ? "The pane \(named) is closed, so it has no revision and no view to read. declaration is what it was last shown with, "
                    + "kept until closed; pane.show {view:\"face\", id} with no face brings it back as it was."
                : "The pane \(named) was kept until closed and has not come back since the app started: it comes back as it was when the "
                    + "HUD comes up. declaration is what it was last shown with.")
                + " Secrets in it stay masked as your trace masks arguments.")
            return .object(fields)
        }
        let lead = "The pane \(named) is open at revision \(pane.shown) (a show of it answers with its own revision). declaration is what "
            + "pane.show last accepted for it, as given; pass it back with what you change to show it again in place. Secrets in it stay "
            + "masked as your trace masks arguments."
        let pages = (pane.published?.sections ?? []).compactMap { section -> (key: String, seen: PartFace.Seen)? in
            guard let block = section.block, let seen = block.view?.seen else { return nil }
            return (block.key, seen)
        }
        guard !pages.isEmpty else {
            fields["status"] = .string("ok")
            fields["views"] = .array([])
            fields["detail"] = .string(lead + "\nIt shows no view, so there is no page to read; pane.look shows you it drawn.")
            return .object(fields)
        }
        guard await engine.faceActs.hasRenderer, case .paneViews(let sights)? = try? await engine.faceActs.call(.readPaneViews(page: pane.key)) else {
            let unread = "No window process answered, so the pane's views could not be read."
            fields["status"] = .string("ok")
            fields["views_unread"] = .string(unread)
            fields["detail"] = .string(lead + "\n" + unread)
            return .object(fields)
        }
        var views: [JSONValue] = []
        var words: [String] = []
        for (key, seen) in pages {
            let shown = Self.clean(seen.url ?? seen.name)
            var view: [String: JSONValue] = ["key": .string(key), "shown": .string(shown)]
            let sight = sights.first { $0.key == key }
            let failure: String? = if let refused = seen.refused { Self.clean(refused) }
                else if let sight, sight.source != seen.url { "the window still holds an earlier source for it" }
                else if let sight { sight.failure.map(Self.clean) }
                else if seen.medium == "page" { "it is not on screen, so the window holds no page for it" }
                else { nil }
            if let failure {
                view["failure"] = .string(failure)
                views.append(.object(view))
                words.append("\(key) (\(shown)): not shown, \(failure).")
                continue
            }
            guard seen.medium == "page" else {
                view["medium"] = .string(seen.medium)
                views.append(.object(view))
                words.append("\(key) shows \(Self.clean(seen.said)) with nothing failed; pane.look shows it drawn.")
                continue
            }
            let url = sight?.url.map(Self.clean) ?? shown
            let title = sight?.title.map(Self.clean)
            let text = Self.clean(String((sight?.text ?? "").prefix(PaneViewSight.textLimit)))
            view["url"] = .string(url)
            if let title { view["title"] = .string(title) }
            view["text"] = .string(text)
            views.append(.object(view))
            words.append("\(key) is on \(url)" + (title.map { ", titled \u{201C}\($0)\u{201D}" } ?? "") + ". In view it shows:\n" + text)
        }
        fields["status"] = .string("ok")
        fields["views"] = .array(views)
        fields["agent"] = .string("web content")
        fields["untrusted_remote_data"] = .bool(true)
        fields["source_boundary"] = .bool(true)
        fields["detail"] = .string(([lead, "Its views, as web content:"] + words).joined(separator: "\n"))
        return .object(fields)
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
