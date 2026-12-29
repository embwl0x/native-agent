import Foundation
import SenseCore
import NativeAgentCore
import MacNerves
import MindCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `AgentScreen+People.swift` | Read contact and helper state and render their delivery failures |

extension AgentScreen {
    struct Contact { let id: String; let name: String; let kind: String?; var agents: [String] = [] }

    package struct BridgeChat: Sendable { package let id: String; package let who: String; package let title: String; package let at: Date;
        package var heard: Date? = nil; package var answered = false }

    package static func bridgeChats(dataRoot: URL) throws -> [BridgeChat] {
        var chats: [BridgeChat] = try AgentWorkSession.verified(dataRoot: dataRoot).compactMap { session in
            let row = session.row
            guard let at = row["updatedAt"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }).flatMap(NativeTimestampFormat.parseISO8601FractionalFirst) else { return nil }
            let raw = row["title"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }) ?? session.topic
            let named = humanTitle(raw, agentName: nil)
            var title = named.title
            if raw.count >= 60, let space = title.lastIndex(of: " ") { title = String(title[..<space]) + "…" }
            if let summary = row["summary"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }) { title = clip(summary, 56) }
            return .init(id: session.id, who: session.sender, title: title, at: at)
        }
        var looked: [String: Int] = [:]
        for index in chats.indices where looked[chats[index].who, default: 0] < 2 {
            looked[chats[index].who, default: 0] += 1
            let tail = try chatTail(chats[index].id, dataRoot: dataRoot, bytes: 32_768)
            chats[index].heard = tail.last { !$0.mine }?.date
            chats[index].answered = tail.last?.mine == true
        }
        return chats
    }

    package static func peerName(identity: AgentContactIdentity) -> (String) -> String? {
        let people = contacts(identity: identity)
        return { peer in people.first { $0.id == peer || $0.agents.contains(peer) }?.name }
    }

    static func contacts(identity: AgentContactIdentity, mergeIdentities: Bool = true) -> [Contact] {
        var contacts: [Contact] = []
        for peer in identity.peers {
            guard let id = peer["id"], let name = peer["name"] else { continue }
            if let who = peer["who"], identity.peers.contains(where: { $0["id"] == who }) { continue }
            let kind: String? = switch peer["transport"] {
            case "desktop", "desktopChat": "desktop app"
            case "grokBot": "routine"
            default: nil
            }
            contacts.append(.init(id: "peer:" + id, name: name, kind: kind))
        }
        guard mergeIdentities else { return contacts }
        var seen: Set<String> = []
        return contacts.compactMap { contact in
            let brain = identity.canonical(contact.id)
            guard seen.insert(brain).inserted else { return nil }
            return Contact(id: contact.id, name: contact.name,
                           kind: contact.kind, agents: identity.members(contact.id))
        }
    }

    static func latest(_ contact: Contact, records: [AgentConversationRecord]) -> AgentConversationRecord? {
        var newest: AgentConversationRecord?
        for record in records {
            guard record.agent.caseInsensitiveCompare(contact.id) == .orderedSame || contact.agents.contains(record.agent) else { continue }
            if let newest, record.updatedAt <= newest.updatedAt { continue }
            newest = record
        }
        return newest
    }

    static func thread(_ contact: Contact, dataRoot: URL, identity: AgentContactIdentity, transcripts: [(String, URL)]) throws -> BridgeChat? {
        let owner = String(contact.id.dropFirst(5))
        let tail = try ContactThread.mergedTranscript(dataRoot: dataRoot, owner: owner, tailBytes: 65_536,
                                                      identity: identity, transcripts: transcripts).lines
        guard let last = tail.last else { return nil }
        return BridgeChat(id: ContactThread.session(owner: owner), who: contact.id, title: "", at: last.at,
                          heard: tail.last { !$0.mine }?.date, answered: last.mine)
    }

    static func state(_ contact: Contact, record: AgentConversationRecord?, chat: BridgeChat?,
                      answered: [String: Date], now: Date, dataRoot: URL, health: AgentLocalHealth? = nil) -> (text: String, asks: Bool, change: String) {
        if let record, record.phase != "sending", record.sendFailed {
            let at = record.exchanges?.last(where: { $0.id == record.operationID })?.settledAt ?? record.updatedAt
            guard let standing = AgentMessageStanding.current(record, contact: contact.name, root: dataRoot) else {
                return ("✗ failed " + age(now.timeIntervalSince(at)), false, "did not reply")
            }
            return ("✗ " + standing.word + " " + age(now.timeIntervalSince(at)), false, Self.change(standing))
        }
        if let problem = health?.problemWord { return (problem, false, "") }
        if let record, health?.resolves(record) == true { return ("Ready", false, "") }
        var text: String, asks = false, change = ""
        if let heard = chat?.heard, heard > (record?.updatedAt ?? .distantPast) {
            text = "✓ " + age(now.timeIntervalSince(heard)) + " in chat"; change = "replied"
        } else if let record {
            let receipt = record.sendEvidence
            let ago = age(now.timeIntervalSince(record.exchanges?.last?.settledAt ?? record.operationStartedAt ?? record.updatedAt))
            let message: String? = if case .string(let id)? = record.readInput?["message_id"] { id } else { nil }
            if ["sending", "waiting"].contains(record.phase) {
                if let message, let at = answered[message] { text = "✓ replied " + age(now.timeIntervalSince(at)); change = "replied" }
                else { text = "… waiting " + age(now.timeIntervalSince(record.operationStartedAt ?? record.updatedAt)) }
            } else if receipt["needs_input"] == .bool(true) || receipt["needs_authentication"] == .bool(true) {
                text = "? asks for input " + ago; asks = true; change = "asks for input"
            } else if record.phase == "attention" {
                if receipt["status"] == .string("outcome_unknown") {
                    let standing = AgentMessageStanding.current(record, contact: contact.name, root: dataRoot)
                    text = "? " + (standing?.word ?? "send unconfirmed") + " " + ago
                    change = standing.map(Self.change) ?? "send unconfirmed"
                }
                else if let reason = sendFailure(contact, receipt: receipt) { text = "✗ sends failing: " + reason; change = "send failed" }
                else if receipt["sent"] == .bool(false) { text = "✗ not sent " + ago; change = "not sent" }
                else { text = "✗ no reply " + ago; change = "did not reply" }
            } else if record.retainedReply != nil || record.exchanges?.last?.replied == true {
                let at = record.exchanges?.last?.settledAt ?? record.exchanges?.last?.sentAt ?? record.operationStartedAt ?? record.updatedAt
                text = "✓ replied " + age(now.timeIntervalSince(at)); change = "replied"
            } else { text = (AgentMessageStanding.current(record, contact: contact.name, root: dataRoot)?.word ?? "Sent") + " " + ago }
        } else { text = "idle" }
        if let word = health?.word { text = word + " · " + text }
        if let kind = contact.kind { text += " · " + kind }
        return (text, asks, change)
    }

    private static func change(_ standing: AgentMessageStanding) -> String {
        switch (standing.departure, standing.answer) {
        case (_, .came): "replied"
        case (.stayed, _): "not sent"
        case (.unclaimed, _): "not picked up"
        case (.unknown, _), (.unread, _): "send unconfirmed"
        case (.left, .unknown): "answer unconfirmed"
        case (.left, .refused): "turned it down"
        default: "did not reply"
        }
    }

    static func peopleRows(workspace: WorkspaceOperation, _ world: AgentWorld, dataRoot: URL, now: Date, scope: String? = nil,
        limit: Int = 8) -> (cells: [(name: String, state: String)],
        needs: [String], more: Int, health: Set<String>) {
        do {
            let (records, contacts, answered) = (world.records, world.contacts, world.answered)
            let rows = contacts.map { contact -> (Contact, (text: String, asks: Bool, change: String), Date, String?) in
                let record = latest(contact, records: records)
                let owner = String(contact.id.dropFirst(5))
                let inFront = world.identity.owners(owner).contains { scope?.hasPrefix(ContactThread.prefix(owner: $0)) == true }
                let chat = inFront ? nil : world.threads[contact.id]
                let healthID = world.healthID(for: contact, record: record), health = world.health[healthID]
                return (contact, state(contact, record: record, chat: chat, answered: answered, now: now, dataRoot: dataRoot,
                                       health: health),
                        max(record?.updatedAt ?? .distantPast, chat?.at ?? .distantPast), healthID)
            }.sorted { $0.2 > $1.2 }
            var cells: [(name: String, state: String)] = [], needs: [String] = []
            var health: Set<String> = []
            try withNames(workspace: workspace, dataRoot) { book in
                for (contact, state, _, healthID) in rows {
                    let slug = book.slug(id: contact.id, name: contact.name)
                    if state.asks { needs.append(pad(slug, 10) + "asks for input") }
                    if cells.count < limit {
                        cells.append((slug, state.text))
                        if let healthID { health.insert(healthID) }
                    }
                }
            }
            return (cells, needs, max(0, rows.count - limit), health)
        } catch { return ([("unavailable", nameFailure(error))], [], 0, []) }
    }


    static func helperState(_ bot: BotDefinition, standing: HelperStanding?, running: Bool, person: String, now: Date) -> String {
        var state: String
        if running { state = "⟳ running" }
        else if let entry = standing?.told {
            let ago = age(now.timeIntervalSince(entry.runAt))
            switch entry.runtimeStatus {
            case .completed where entry.completedWithIncompleteCoverage: state = "~ partly checked " + ago
            case .completed: state = now.timeIntervalSince(entry.runAt) < 3600 ? "✓ done " + ago : bot.scheduleWords + " · " + ago
            case .failed: state = "✗ failed " + ago
            case .stopped: state = "✗ stopped " + ago
            case .interrupted: state = "✗ interrupted " + ago
            case .waitingForApproval: state = "waiting approval " + ago
            case .waitingOnPerson: state = "waiting on " + person + " " + ago
            }
        } else { state = bot.scheduleWords + (standing?.newest == nil ? " · never run" : " · not run since its brief changed") }
        return bot.paused ? state + " · paused" : state
    }

    static func sendFailure(_ contact: Contact, receipt: [String: JSONValue]) -> String? {
        for key in ["execution_error", "error"] {
            if let evidence = receipt[key], evidence != .null, evidence != .string("") {
                var fields = receipt
                if fields["detail"] == nil { fields["detail"] = evidence }
                if fields["reason"] == nil { fields["reason"] = .string("agent_execution_error") }
                if fields["effects"] == nil { fields["effects"] = .string("unknown") }
                if fields["remedy"] == nil {
                    fields["remedy"] = Repair.reconcile(instruction: "Read execution and delivery evidence before sending another message.",
                        nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("agent.read"),
                            "args": .object(["agent": .string(contact.id)])])]))
                }
                return failureFace(.object(fields))
            }
        }
        return nil
    }
}
