import Synchronization
import Foundation
import os
import NativeAgentCore
import PersistenceCore
import MindCore
import SenseCore
import DeskCore
// Blueprint: | `SessionTurnDelivery.swift` | Session-owned live delivery and exact-run repair debt |

public enum SessionTurnDelivery {
    public struct Context: Sendable {
        public let dataRoot: URL
        public let sessionID: String
        public let runID: String
        public let surface: String
        public let route: ChatToolSessionContext.ReplyRoute?
    }

    public struct Recipient: Sendable {
        public let progress: TurnEventSink
        public let finish: @Sendable (_ failure: (any Error)?) async -> Void
        public init(progress: @escaping TurnEventSink, finish: @escaping @Sendable (_ failure: (any Error)?) async -> Void = { _ in }) {
            self.progress = progress
            self.finish = finish
        }
    }

    public typealias Resolver = @Sendable (Context, Turn) async throws -> Recipient?
    private struct Mount: Sendable { let id: UUID; let recipient: Recipient }
    private static let mounts = Mutex([String: Mount]())
    private static func key(_ root: URL, _ session: String, _ run: String) -> String {
        root.standardizedFileURL.path + "\u{1f}" + session + "\u{1f}" + run
    }

    public static func mount(dataRoot: URL, sessionID: String, runID: String, recipient: Recipient) -> UUID {
        let id = UUID()
        mounts.withLock { $0[key(dataRoot, sessionID, runID)] = Mount(id: id, recipient: recipient) }
        return id
    }

    public static func unmount(dataRoot: URL, sessionID: String, runID: String, lease: UUID) {
        mounts.withLock {
            let key = key(dataRoot, sessionID, runID)
            if $0[key]?.id == lease { $0.removeValue(forKey: key) }
        }
    }

    public static func presentingTools(_ sink: @escaping TurnEventSink) -> TurnEventSink {
        let shown = ShownToolNames()
        return { event in
            if let event = Self.presented(event, names: shown) { await sink(event) }
        }
    }

    static func presented(_ event: TurnStreamEvent, names: ShownToolNames) -> TurnStreamEvent? {
        switch event {
        case .toolUse(let id, let name, let input):
            let call = names.use(name, input: input, id: id)
            return .toolUse(id: id, name: call.name, input: call.input)
        case .toolResult(let id, let name, let output):
            return .toolResult(id: id, name: names.result(name, id: id), output: output)
        case .notice(let kind, let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : .notice(kind: kind, text: trimmed)
        case .final, .error: return nil
        default: return event
        }
    }

    @concurrent private static func conversationDestination(sessionID: String, dataRoot: URL) async throws
        -> (required: Bool, route: ChatToolSessionContext.ReplyRoute?) {
        if !owesLiveDelivery(try SessionConversation.checkedKind(sessionID, dataRoot: dataRoot)) { return (false, nil) }
        return (true, try await HumanConversationReader.readForSessionDelivery(sessionID: sessionID, dataRoot: dataRoot))
    }

    private static func owesLiveDelivery(_ kind: ChatThreadKind?) -> Bool { !(kind == .builder || kind == .agent || kind == .ephemeral) }

    private static func open(dataRoot: URL, sessionID: String, runID: String, surface: String, turn: Turn,
                             resolver: Resolver?) async -> Recipient? {
        let mounted = mounts.withLock { $0[key(dataRoot, sessionID, runID)]?.recipient }
        var route = turn.replyRoute ?? turn.envelope?.deliveryRoute
        let recipient: Recipient?
        var unavailable: String?
        var needsDelivery = true
        do {
            if let mounted { recipient = mounted }
            else {
                if route == nil || route?.surface == "caller-result" {
                    let destination = try await conversationDestination(sessionID: sessionID, dataRoot: dataRoot)
                    needsDelivery = destination.required
                    route = destination.route
                }
                if let route {
                    recipient = try await resolver?(Context(dataRoot: dataRoot, sessionID: sessionID, runID: runID,
                        surface: route.surface, route: route), turn)
                } else { recipient = nil }
            }
        }
        catch {
            recipient = nil
            unavailable = TurnTraceRedactor.redactText(String(describing: error))
        }
        if recipient == nil && needsDelivery && owesLiveDelivery(SessionConversation.kind(sessionID, dataRoot: dataRoot)) {
            RepairOwed.owe(dataRoot, id: "session-delivery:" + sessionID + ":" + runID, kind: .run,
                operation: "session.delivery:" + sessionID + ":" + runID, owner: "Conversation delivery",
                words: "Live delivery is still owed for run \(runID) in conversation \(sessionID). "
                    + (unavailable ?? "The recorded destination or its recipient is unavailable; the transcript remains saved."),
                lever: "A saved answer or verified silence for run \(runID), including one saved by recovery, settles this, and the run releases it if it fails or stops without an answer; the recorded route owns any outstanding delivery, so do not invent a route or repeat the run's work.")
        }
        do {
            let turnID = turn.id
            TurnTraceBus.fire(TurnTraceEvent(turnId: turnID, kind: "turn.deliveryAttached",
                sessionId: sessionID, surface: route?.surface ?? surface, payload: .object([
                    "runId": .string(runID), "live": .bool(recipient != nil), "required": .bool(needsDelivery),
                    "recipient": .string(mounted != nil ? "mounted" : recipient != nil ? "resident" : needsDelivery ? "unavailable" : "not-needed"),
                    "detail": unavailable.map(JSONValue.string) ?? .null
                ]), turn: turn))
        }
        return recipient
    }

    static func withDelivery<T>(dataRoot: URL, sessionID: String, runID: String, surface: String,
        observer: TurnEventSink?, turn: Turn, resolver: Resolver?, isolation: isolated (any Actor)? = #isolation,
        operation: (@escaping TurnEventSink) async throws -> T) async rethrows -> T {
        let recipient = await open(dataRoot: dataRoot, sessionID: sessionID, runID: runID, surface: surface,
                                   turn: turn, resolver: resolver)
        let progress: TurnEventSink = { event in
            await recipient?.progress(event)
            await observer?(event)
        }
        do {
            let result = try await operation(progress)
            await settle { await recipient?.finish(nil) }
            return result
        } catch {
            await settle { await recipient?.finish(error) }
            throw error
        }
    }
}
