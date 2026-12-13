import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+PaneRead.swift` | pane.read: what each view in the agent's pane holds now: a source that failed to load or play, said as the window holds it, and for each live page what it shows now as the window process holds it (the address it is on after the user's clicks, its title and the text in its viewport, from one snapshot of the page the pane was admitted with), or why it could not be read (refused, not seen, an earlier source still in the window, failed); every field and the words built from the same values through the redactor browser.read_text uses, an address's user and password dropped; marked as web content; with no window, nothing to read |

extension AppToolExecutor {
    @MainActor
    func runPaneRead(input: [String: JSONValue], turn: Turn) async -> JSONValue {
        let engine = NativeAgentEngine.forRoot(quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let given = JSONValue.trimmedStringOrEmpty(input["__session_id"])
        let session = given.isEmpty ? turn.session ?? "" : given
        let id = JSONValue.trimmedStringOrEmpty(input["id"])
        var fields: [String: JSONValue] = ["target": .string("pane"), "verb": .string("read"), "effects": .string("none")]
        let pane: ConversationPanes.Pane
        do { pane = try await engine.panes.pick(session, id) } catch {
            let refusal = ConversationPanes.refusal(error)
            return Self.interactionFailure(refusal.failure.code, refusal.failure.message, extra: fields)
        }
        fields["pane"] = .string(pane.id)
        let pages = (pane.published?.sections ?? []).compactMap { section -> (key: String, seen: PartFace.Seen)? in
            guard let block = section.block, let seen = block.view?.seen else { return nil }
            return (block.key, seen)
        }
        guard !pages.isEmpty else {
            fields["status"] = .string("ok")
            fields["views"] = .array([])
            fields["detail"] = .string("The pane \(pane.id) shows no view, so there is nothing to read; pane.look shows you the rest.")
            return .object(fields)
        }
        guard await engine.faceActs.hasRenderer, case .paneViews(let sights)? = try? await engine.faceActs.call(.readPaneViews(page: pane.key)) else {
            return Self.interactionFailure("no_window", "No window process answered, so the pane's pages could not be read.", extra: fields)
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
        fields["detail"] = .string(words.joined(separator: "\n"))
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
