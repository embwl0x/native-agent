import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `QuietToolHost.swift` | UI-backed app actions |

@MainActor public protocol QuietToolHost: QuietSettingsHost {
    var activeChatSessionId: String { get }
    func pageRead(_ page: QuietToolPage, turn: Turn) async -> [JSONValue]
    func readDocument(_ subject: DocumentSubject, surface: String) async throws -> String
    /// The document or structured item the page's owner answers; offset reads a current collection page.
    /// Nil means this owner has no such reader. A declared reader's refusal throws.
    func pageBody(page: String, item: String, offset: Int, turn: Turn) async throws -> String?
    func pageItem(page: String, named: String) async -> (id: String, open: String?)?
    func pageItemText(page: String, item: String, rows: Bool, turn: Turn) async -> String?
    /// Empty sessionId targets the visible conversation.
    func composerState(sessionId: String, turn: Turn) async -> [String: JSONValue]
    func runComposer(
        verb: String, value: String, choice: String, sessionId: String, attachments: [URL], reachesUser: Bool,
        turnSessionId: String, turn: Turn
    ) async -> QuietComposerOutcome
    func runChatSession(verb: String, input: [String: JSONValue], reachesUser: Bool, turn: Turn) async -> JSONValue
    func composerFence(verb: String, value: String, sessionId: String, reachesUser: Bool, turnSessionId: String, turn: Turn)
        async -> QuietComposerOutcome?
    func chatSessionFence(verb: String, input: [String: JSONValue], reachesUser: Bool, turn: Turn) async -> JSONValue?
    func runCardControl(id: String, sessionID: String, choice: String?) async throws
    func runUpkeep(verb: String, input: [String: JSONValue], turn: Turn) async -> (ok: Bool, detail: String, fields: [String: JSONValue])
    /// A host verb's own argument checks (`upkeep`, `connections`, `provider`): the targets, names, ids and values it accepts, read without
    /// effect; nil when they hold. The gate runs them before any card; they are the verb owner's `prepare`, which its run calls too.
    func verbFence(tool: String, verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue?
    func inbox(verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue
    func inboxFence(verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue?
    func runMind(verb: String, input: [String: JSONValue], turn: Turn) async -> (ok: Bool, detail: String, fields: [String: JSONValue])
    /// Part execution retains peers and the originating operation's ceilings and callbacks.
    func managePart(verb: String, input: [String: JSONValue], steer: [String], turn: Turn,
                    invocation: Parts.Invocation) async -> (ok: Bool, detail: String, fields: [String: JSONValue])
    func connections(verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue
    func provider(verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue
}
