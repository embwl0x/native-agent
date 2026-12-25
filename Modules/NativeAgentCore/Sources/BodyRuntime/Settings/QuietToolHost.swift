import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `QuietToolHost.swift` | UI-backed app actions |

@MainActor public protocol QuietToolHost: SettingsHost {
    var activeChatSessionId: String { get }
    var doctorItemReads: [String] { get }
    func pageRead(_ page: QuietToolPage, turn: Turn) async -> [JSONValue]
    func readDocument(_ subject: DocumentSubject, surface: String) async throws -> String
    func pageBody(page: String, item: String, offset: Int, turn: Turn) async throws -> String?
    func pageItem(page: String, named: String) async -> (id: String, open: String?)?
    func pageItemText(page: String, item: String, rows: Bool, turn: Turn) async -> String?
    func composerState(sessionId: String, turn: Turn) async -> ComposerReading
    func runComposer(
        verb: String, value: String, choice: String, sessionId: String, attachments: [URL], reachesUser: Bool,
        turnSessionId: String, made: MadeAsk?, turn: Turn
    ) async -> QuietComposerOutcome
    func runChatSession(verb: String, input: [String: JSONValue], reachesUser: Bool, turn: Turn) async throws -> JSONValue
    func composerFence(verb: String, value: String, sessionId: String, reachesUser: Bool, turnSessionId: String, turn: Turn)
        async -> QuietComposerOutcome?
    func chatSessionFence(verb: String, input: [String: JSONValue], reachesUser: Bool, turn: Turn) async -> JSONValue?
    func runCardControl(id: String, sessionID: String, choice: String?) async throws
    func runUpkeep(verb: String, input: [String: JSONValue], turn: Turn) async throws -> (ok: Bool, detail: String, fields: [String: JSONValue])
    func verbFence(tool: String, verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue?
    func inbox(verb: String, input: [String: JSONValue], turn: Turn) async throws -> JSONValue
    func inboxFence(verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue?
    func runMind(verb: String, input: [String: JSONValue], turn: Turn) async throws -> (ok: Bool, detail: String, fields: [String: JSONValue])
    func managePart(verb: String, input: [String: JSONValue], steer: [String], turn: Turn,
                    invocation: Parts.Invocation) async -> (ok: Bool, detail: String, fields: [String: JSONValue])
    func connections(verb: String, input: [String: JSONValue], turn: Turn) async throws -> JSONValue
    func provider(verb: String, input: [String: JSONValue], turn: Turn) async throws -> JSONValue
}
