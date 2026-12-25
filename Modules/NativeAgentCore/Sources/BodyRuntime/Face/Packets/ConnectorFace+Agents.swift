import SenseCore
import MindCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import DeskCore
import PersistenceCore
// Blueprint: | `ConnectorFace+Agents.swift` | Connectors' agent rows: each agent once, whether we can reach each other, what was last said and what became of it if it was mine (or that this one's history could not be read, and why), opening its live thread (`page:home/agent/<id>`), its route and proof in `agent-connection:<id>`, and the user's send; Connect, Test and Disconnect ask in a new Mac chat; a read never discovers; each row is a door call, and the agent verbs no other verb runs run here |

@MainActor public protocol AgentContactsFaceHost {
    func askInNewChat(_ words: String) async throws -> String
}

extension NativeAgentEngine {
    var agentFacePaths: [URL] {
        ["agents/peers.json", AgentConversationStore.relativePath, "agents/discovery.json", "agents/recipes/", "agents/local-health.json", "chat/sessions.json"]
            .map { dataRoot.appendingPathComponent($0) }
    }

    static let agentConnection = "agent-connection:"

    @MainActor func agentConnectionText(_ item: String) throws -> String? {
        guard item.hasPrefix(Self.agentConnection) else { return nil }
        let row = try contactRow(String(item.dropFirst(Self.agentConnection.count)))
        return row.connection(historyFailure: contactThreads.contactRefreshError
            .map { "Our history could not be read: " + NativeAppSecretRedactor.redactText($0) } ?? contactThreads.unread[row.id])
    }

    static let agentFaceNotifications = [ChatGPTDotIPCTransport.DidChange.name, ContactThreadReadouts.ContactsDidChange.name]

    @concurrent func agentFace() async throws -> [PartFace.Section] {
        let state = await MainActor.run {
            (error: contacts.loadError, loaded: contacts.loaded, doors: contacts.doors,
             threads: (contacts: contactThreads.contacts, lines: contactThreads.lines, unread: contactThreads.unread,
                       flights: contactThreads.latestFlights, waiting: contactThreads.waiting, failure: contactThreads.contactRefreshError))
        }
        if let error = state.error {
            throw PartCallError(code: "contacts_unavailable", message: AgentPeerStore(dataRoot: dataRoot).fileURL.path + ": " + error)
        }
        guard state.loaded else { throw PartFaces.StillReading() }
        let primary = state.doors.filter(\.primary)
        let quiet = primary.isEmpty
            ? [PartFace.Row(id: "agents.none", title: "No agent contacts or supported apps found on this Mac.", tone: .quiet)] : []
        let history: AgentHistory = if let failure = state.threads.failure {
            .unread(NativeAppSecretRedactor.redactText(failure))
        } else {
            .last(state.threads.contacts.reduce(into: [:]) { last, contact in
                if let reason = state.threads.unread[contact.id] {
                    last[contact.id] = (reason, nil, nil)
                    return
                }
                let lines = state.threads.lines[contact.id] ?? []
                guard let line = lines.last else { return }
                let words = ContactThreadReadouts.firstLine(line.text)
                guard !words.isEmpty else { return }
                let speaker = line.byPerson ? "You" : line.fromAgent ? "Me" : contact.name
                last[contact.id] = (NativeAppSecretRedactor.redactText(speaker + ": " + TodayWords.bounded(words, limit: 160)),
                                    contact.newest(in: lines, flight: state.threads.flights[contact.id],
                                                   waiting: state.threads.waiting.contains(contact.id))?.word, line.at)
            })
        }
        return [.init(id: ConnectorReadiness.connectionsSection, title: ConnectorReadiness.connectionsTitle, style: .list,
                      rows: quiet + primary.map { agentDoorRow($0, history: history) } + [.init(id: "agents.look", title: "More agents on this Mac",
            detail: "I look for agents and AI apps I could talk with. I may start one briefly to ask what it can do.",
            symbol: "magnifyingglass", actions: [.init(id: "discover", label: "Look for agents", call: .init("agent.look"))])])]
    }

    private enum AgentHistory {
        case last([String: (words: String, standing: String?, at: Date?)])
        case unread(String)
    }

    private func agentDoorRow(_ row: AgentContactRow, history: AgentHistory) -> PartFace.Row {
        var detail = [row.reach], at: String?
        if row.contact != nil {
            switch history {
            case .unread(let reason): detail.append("I couldn't read our history. " + reason)
            case .last(let said):
                if let last = said[row.id] { detail += [last.words, last.standing].compactMap { $0 }; at = last.at.map(NativeTimestampFormat.plainZulu) }
            }
        }
        func ask(_ ask: String) -> PartFace.Call { .init("agent.ask_in_chat", ["agent": .string(row.id), "ask": .string(ask)]) }
        var actions = [PartFace.Action(id: "connect", label: "Connect", role: .primary, doors: ["mac"], call: ask("connect"))]
        if row.contact != nil {
            actions = row.repliesOnly ? [] : [PartFace.Action(id: "test", label: "Send a test message", doors: ["mac"], call: ask("test"))]
            if row.reconnects {
                actions.insert(.init(id: "reconnect", label: "Reconnect", doors: ["mac"], call: ask("connect")), at: 0)
            }
            actions.append(PartFace.Action(id: "disconnect", label: "Disconnect agent", doors: ["mac"], call: ask("disconnect")))
        }
        var setup: [PartFace.Row] = []
        if let contact = row.contact, contact.transport == .grokBot, ["creating", "secure-paste"].contains(contact.grokSetup ?? "") {
            let peer: [String: PartFace.Value] = ["agent": .string(contact.id)]
            setup.append(.init(id: "agent-grok:" + contact.id, title: "Routine credentials", detail: contact.grokSetup == "creating"
                ? """
                    Routine setup is unfinished. Connect gives the steps: send its one message in the Grok Bot chat, then copy the routine's webhook \
                    address and key with Grok Bot's own Copy and paste them securely.
                    """
                : "Grok Bot setup is unfinished. Paste the routine's webhook address and key securely, together or one after the other.",
                tone: .attention, actions: [.init(id: "paste", label: "Paste credentials securely", doors: ["mac"],
                                                  call: .init("agent.grok_paste", peer))]))
            if contact.grokConversation == nil {
                setup.append(.init(id: "agent-grok-bot:" + contact.id, title: "Grok Bot name", detail: """
                    Connect's steps name the Grok Bot chat its setup message goes to. For another Bot's chat, enter that Bot's exact sidebar name \
                    here, then Connect again.
                    """, control: .field("", placeholder: "Bot name", call: .init("agent.grok_bot", peer))))
            }
        }
        var table: [PartFace.Row] = []
        if let contact = row.contact, contact.canReadTable {
            let on = contact.readsDesk == true
            let about = "It can look at my Desk and the pieces on it. It changes nothing itself; it asks me."
            table.append(.init(id: "agent-desk:" + contact.id, title: "Reads my Desk",
                detail: contact.lastRead.map { about + "\nLast " + $0.words(desk: "my Desk") } ?? about,
                control: .toggle(on, confirm: on ? nil : "Let \(row.displayName) read my Desk and the pieces on it?",
                                 call: settingSetCall("agent.reads_desk_" + contact.id))))
        }
        var nested = setup + table
        if row.contact != nil || row.address != nil {
            nested.append(.init(id: Self.agentConnection + row.id, title: row.contact == nil ? "Where it is" : "How we're connected", open: "page:connectors/" + Self.agentConnection + row.id))
        }
        return .init(id: "agent:" + row.id, title: row.displayName, detail: detail.joined(separator: "\n"), value: row.pillWord, at: at,
            symbol: "person.2", tone: row.state == .connected ? .live : setup.isEmpty ? nil : .attention,
            open: row.contact == nil ? nil : "page:home/agent/" + row.id, actions: actions, rows: nested.isEmpty ? nil : nested)
    }

    @MainActor func agentsRefresh() async throws -> String? {
        try await contactThreads.refreshContacts()
        return nil
    }

    @MainActor func agentsLook() async throws -> String? {
        _ = await AgentDiscoverySession.shared.candidates(refresh: true, dataRoot: dataRoot)
        let found = try await contacts.refresh()
        return "\(found.count) agent \(found.count == 1 ? "contact or app is" : "contacts or apps are") listed."
    }

    @MainActor func agentAskInChat(agent: String, ask: String) throws -> HostVerbEffect {
        let contact = try contactRow(agent)
        let prompt: AgentContactRow.Action
        switch ask {
        case "connect": prompt = .connect
        case "test": prompt = .test
        case "disconnect": prompt = .disconnect
        default: throw PartCallError(code: "bad_value", message: "ask is connect, test or disconnect; nothing was asked.")
        }
        guard let host = ports.appTools(SecurityCenter(dataRoot: dataRoot), false, self).quietHost() as? any AgentContactsFaceHost else {
            throw PartCallError(code: "unavailable", message: "The Mac's chat is unavailable; nothing was asked.")
        }
        return { try await host.askInNewChat(contact.prompt(prompt)) }
    }

    @MainActor func agentSend(_ input: [String: JSONValue], turn: Turn) async throws -> @MainActor () async -> JSONValue {
        let agent = JSONValue.trimmedScalarTextOrEmpty(input["agent"])
        let text = JSONValue.trimmedScalarTextOrEmpty(input["value"])
        let named = JSONValue.trimmedScalarTextOrEmpty(input["session"])
        let message = JSONValue.trimmedScalarTextOrEmpty(input["message_id"])
        guard message.isEmpty || ContactThread.isMessageID(message) else {
            throw PartCallError(code: "bad_value", message: "message_id is 1 to 128 letters, numbers and dashes. Nothing was sent.")
        }
        guard !text.isEmpty, text.count <= 16_000 else {
            throw PartCallError(code: "bad_value", message: "A message to an agent is between 1 and 16,000 characters. Nothing was sent.")
        }
        let row = try contactRow(agent)
        guard row.contact != nil else { throw NamedRow.stale("\(row.name) is listed but not connected, so nothing was sent.") }
        guard turn.envelope != nil else {
            throw PartCallError(code: "door_unknown", message: "The door this message came from is not known, so nothing was sent.")
        }
        let session: String
        if named.isEmpty { session = try anchoredSession(for: "send it") } else {
            guard try await transcripts.list().contains(where: { $0.id == named }) else {
                throw PartCallError(code: "conversation_unknown", message: "That conversation is not one of yours, so nothing was sent.")
            }
            session = named
        }
        return { [self] in
            let sent = await sendContactMessage(agent: row.id, text: text, session: session, root: dataRoot,
                                                turn: turn.with(\.session, session), messageID: message.isEmpty ? nil : message)
            var receipt = sent.receipt?.objectValue
            if receipt?["exchange"] == nil, let message = receipt?["message_facts"]?.objectValue?["id"] { receipt?["exchange"] = message }
            let facts = receipt?["message_facts"]
            var result: [String: JSONValue]
            if let failure = sent.failure {
                result = Self.connectionsFailure(failure, verb: "agent_send").objectValue ?? [:]
                result["message_facts"] = facts
            } else {
                do { result = try SentToAgent(detail: "Message accepted.", messageFacts: facts).answer(status: "ok").objectValue ?? [:] }
                catch { return Self.connectionsFailure(error, verb: "agent_send") }
            }
            let kept = ["message_facts", "exchange"].compactMap { id in
                receipt?[id].map { JSONValue.object(["id": .string(id), "value": $0]) }
            }
            if !kept.isEmpty { result["page_settlement"] = .object(["committed": .array(kept)]) }
            return .object(result)
        }
    }

    @MainActor func grokPaste(peer: String, turn: Turn) throws -> HostVerbEffect {
        guard let contact = try contactRow(peer).contact, contact.transport == .grokBot,
              ["creating", "secure-paste"].contains(contact.grokSetup ?? "") else {
            throw NamedRow.stale("This contact is not waiting for routine credentials.")
        }
        return { [self] in
            if case .tap(let door, _, _, let page, _)? = turn.personAct?.by, door == "mac", page == "connectors",
               let renderer = turn[FacePresentationPart.self] {
                switch try await faceActs.call(.showGrokSetup(contact: contact.id, operation: UUID()), renderer: renderer) {
                case .acknowledged: return nil
                case .failed(let issue), .refused(let issue): throw issue
                case .cancelled: throw CancellationError()
                default: throw FaceWireError.invalidFeedOrder
                }
            }
            let pasted = try await GrokBotConnection.pasteClipboard(peer: contact.id, dataRoot: dataRoot)
            if pasted.complete, let close = connectors.platform.closeGrokSecureSetup { try? await close(contact.id) }
            return pasted.words
        }
    }

    @MainActor func grokBot(peer: String, name: String) throws -> HostVerbEffect {
        guard !name.isEmpty else { throw PartCallError(code: "bad_value", message: "Enter the Bot's exact sidebar name. Nothing was saved.") }
        guard let contact = try contactRow(peer).contact, contact.transport == .grokBot, contact.grokSetup != "disconnected",
              contact.grokConversation == nil else {
            throw NamedRow.stale("That is not a Grok Bot contact that can take a Bot name.")
        }
        return { [self] in
            try GrokBotConnection.selectBot(peer: contact.id, name: name, dataRoot: dataRoot)
            return "Bot selected. Connect again for the setup steps in that Bot's chat."
        }
    }

    @MainActor private func contactRow(_ named: String) throws -> AgentContactRow {
        try NamedRow.find(named, kind: "agent", in: contacts.rows,
            ids: { [$0.id] + ($0.contact.map { [$0.id] } ?? []) }, names: { [$0.name] + ($0.contact.map { [$0.name] } ?? []) },
            shown: { "\($0.name) (\($0.id))" })
    }

    @MainActor private func anchoredSession(for purpose: String) throws -> String {
        guard let session = try ConversationAnchor.checkedCurrent(dataRoot: dataRoot)?.sessionId else {
            throw PartCallError(code: "conversation_required", message: "Open a chat with me, then choose this again so I can \(purpose) there.")
        }
        return session
    }
}

struct SentToAgent: DoorAnswer {
    let detail: String
    let messageFacts: JSONValue?
}
