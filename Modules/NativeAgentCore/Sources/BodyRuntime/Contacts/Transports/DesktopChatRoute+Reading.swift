import AppKit
import Foundation
import SenseCore
import MacNerves
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `DesktopChatRoute+Reading.swift` | Bind a sent message to the chat it went to and read the answer that follows its own row. |

extension DesktopChatRoute {
    static func unbound(peerID: String, app: String) -> [String: JSONValue] {
        ["status": .string("outcome_unknown"), "sent": .bool(true), "completed": .bool(false), "chat_unbound": .bool(true),
         "read_with": .object(["tool": .string("agent_read"), "input": .object(["agent": .string("peer:" + peerID)])]),
         "detail": .string("""
            Sent, but the chat it went to in \(app) had no name yet, so its answer can't be read from here. Open that chat in \(app), then read \
            this conversation with agent.read, which binds it; agent.cancel lets it go. Messages to this conversation wait until one of the two.
            """)]
    }

    private struct Sent: Sendable {
        let row: AgentConversationSentRow?
        let prompt: String?
        let unbound: Bool
    }

    private static func sent(peerID: String, thread: String?, send: String?, dataRoot: URL) throws -> Sent? {
        let mine = try AgentConversationStore(dataRoot: dataRoot).records(reconcilingApprovals: false).filter { $0.agent == "peer:" + peerID }
        let record = send.map { send in mine.first { $0.operationID == send } }
            ?? thread.flatMap { thread in
                mine.filter { $0.conversationID == thread }
                    .max { ($0.operationStartedAt ?? .distantPast) < ($1.operationStartedAt ?? .distantPast) }
            }
        guard let record, let exchange = record.exchanges?.last(where: { $0.id == record.operationID }) else { return nil }
        return Sent(row: exchange.sentRow, prompt: exchange.wholePrompt, unbound: AgentConversationSession.unboundChat(record))
    }

    private func opener(of sent: Sent, in turns: [ChatRow], dataRoot: URL) throws -> String? {
        guard let first = turns.first(where: \.user)?.text else { return nil }
        if let row = sent.row { return row.place == 1 && row.wrote(first) ? first : nil }
        guard let prompt = sent.prompt else { return nil }
        let name = try AgentBridgeRuntime.configuredNames(dataRoot: dataRoot).agent
        return [prompt, name + " here — " + prompt].contains { AgentConversationSentRow(text: $0).wrote(first) } ? first : nil
    }

    func read(mac: MacOperationContext, peerID: String, thread: String?, send: String?, dataRoot: URL) async -> JSONValue {
        var fields: [String: JSONValue] = ["agent": .string("peer:" + peerID), "transport": .string("desktopChat"), "sent": .bool(true)]
        func waiting(_ detail: String) -> JSONValue {
            fields["status"] = .string(thread == nil ? "nothing_to_read" : "waiting")
            fields["completed"] = .bool(false)
            fields["detail"] = .string(detail)
            return .object(fields)
        }
        do {
            let sent = try await Task.detached { try Self.sent(peerID: peerID, thread: thread, send: send, dataRoot: dataRoot) }.value
            var first: String?
            if let thread {
                fields["conversation_id"] = .string(thread)
                fields["read_with"] = Self.readWith(peerID: peerID, title: thread)
                first = try await Task.detached { try Self.firsts(peerID: peerID, dataRoot: dataRoot)[thread] }.value
                guard first != nil else {
                    fields["status"] = .string("nothing_to_read")
                    fields["detail"] = .string("""
                        The chat \u{201C}\(thread)\u{201D} has no saved opening message, so it can't be recognised; nothing was read.
                        """)
                    return .object(fields)
                }
            } else if sent?.unbound != true {
                return waiting("No chat in \(appName) is bound to this conversation yet; nothing was read.")
            }
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
                return waiting("\(appName) isn't open, so the answer wasn't read. Nothing changed.")
            }
            let snapshot = try await passiveRead(mac: mac)
            guard let title = snapshot.title, title != untitled else {
                return waiting("\(appName) isn't showing a named chat, so the answer wasn't read. Nothing changed.")
            }
            if thread == nil, let sent {
                first = try await Task.detached { try opener(of: sent, in: snapshot.turns, dataRoot: dataRoot) }.value
                guard first != nil else {
                    return waiting("\u{201C}\(title)\u{201D}, the chat \(appName) is showing, doesn't open with this message, so it was not bound.")
                }
            }
            let ours = opensWith(snapshot.turns, first)
            guard title == thread || ours else {
                return waiting("""
                    \(appName) is showing another chat, so the answer wasn't read. Nothing changed; read again while the right chat is showing, \
                    or send the next message, which reopens it.
                    """)
            }
            if title != thread {
                let opening = first
                try await Task.detached {
                    try Self.remember(title, replacing: thread, first: opening, peerID: peerID, dataRoot: dataRoot)
                }.value
                fields["conversation_id"] = .string(title)
                fields["read_with"] = Self.readWith(peerID: peerID, title: title)
            }
            return await answer(ours ? sent : nil, bound: thread == nil, title: title, in: snapshot, peerID: peerID, fields: fields, dataRoot: dataRoot)
        } catch let miss as Mismatch {
            return waiting(said(mac: mac, miss, then: "Nothing was read.").detail)
        } catch let blocker as Blocker {
            return waiting(Blocker.named(blocker.rawValue, "the agent", app: appName) + " Nothing was read.")
        } catch {
            return waiting("\(appName)'s answer couldn't be read: \(error.localizedDescription) Nothing changed; read again.")
        }
    }

    private func answer(_ sent: Sent?, bound: Bool, title: String, in snapshot: Read, peerID: String, fields known: [String: JSONValue],
                        dataRoot: URL) async -> JSONValue {
        var fields = known
        let turns = snapshot.turns
        let mine = turns.indices.filter { turns[$0].user }
        func words(after start: Int, before end: Int) -> String { turns[(start + 1)..<end].map(\.text).joined(separator: "\n\n") }
        func waiting(_ detail: String) -> JSONValue {
            fields["status"] = .string("waiting")
            fields["completed"] = .bool(false)
            fields["detail"] = .string(detail)
            return .object(fields)
        }
        let place: Int? = bound ? (mine.isEmpty ? nil : 0)
            : AgentConversationSentRow.position(of: sent?.row, prompt: sent?.prompt, in: mine.map { turns[$0].text })
        guard let place else {
            if let last = mine.last {
                let latest = words(after: last, before: turns.count)
                if !latest.isEmpty { fields["unverified_reply"] = .string(latest); fields["untrusted_remote_data"] = .bool(true) }
            }
            return waiting("""
                This message's own place in \u{201C}\(title)\u{201D} couldn't be found, so no answer there was taken as its answer. What the chat \
                says last, if anything, is unverified_reply. agent.cancel ends the wait.
                """)
        }
        let last = place == mine.count - 1
        let reply = words(after: mine[place], before: last ? turns.count : mine[place + 1])
        if last, snapshot.generating || reply.isEmpty {
            if !reply.isEmpty { fields["partial_reply"] = .string(reply); fields["untrusted_remote_data"] = .bool(true) }
            return waiting("\(appName) hasn't finished answering in \u{201C}\(title)\u{201D} yet.")
        }
        guard !reply.isEmpty else {
            let latest = words(after: mine[mine.count - 1], before: turns.count)
            if !latest.isEmpty { fields["unverified_reply"] = .string(latest); fields["untrusted_remote_data"] = .bool(true) }
            return waiting("""
                Another message was written in \u{201C}\(title)\u{201D} before this one was answered. What the chat said to that later message, if \
                anything, is unverified_reply. agent.cancel ends the wait.
                """)
        }
        let usedRecipe = recipe
        await Task.detached {
            let store = AgentPeerStore(dataRoot: dataRoot)
            store.recordProof(peerID: peerID, inbound: true, outbound: true)
            store.recordRoundTrip(peerID: peerID, workspace: title, recipe: usedRecipe)
        }.value
        fields.merge(["status": .string("answered"), "completed": .bool(true), "reply": .string(reply), "untrusted_remote_data": .bool(true)]) { $1 }
        return .object(fields)
    }
}
