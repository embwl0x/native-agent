import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import MindCore
import MacNerves
// Blueprint: | `NativeAgentEngine+ConnectorFace.swift` | Assemble the Connectors page and route its verbs |

extension NativeAgentEngine {
    @MainActor func connectorsFaceRead() -> PartFaces.Read {
        let accounts = connectors.faceReader(pages: pages)
        contactThreads.start()
        watchPhoneFace()
        return { [self] in try await connectorsFace(accounts: accounts) }
    }

    @concurrent private func connectorsFace(accounts: PartFaces.Read) async throws -> (face: PartFace, epoch: UInt64) {
        async let accountRead = accounts()
        async let telegramRead = telegramFace()
        async let phoneRead = phoneFaceRow()
        async let agentRead = agentFace()
        let (base, telegram, phone, agents) = try await (accountRead, telegramRead, phoneRead, agentRead)
        let list = base.face.sections.filter { $0.id == ConnectorReadiness.connectionsSection }.map { section -> PartFace.Section in
            var connections = section
            connections.rows = section.rows.map { row in
                guard row.id == "telegram" else { return row }
                var account = row
                account.rows = telegram.settings
                return account
            }
            if !connections.rows.contains(where: { $0.id == "telegram" }) {
                connections.rows.append(.init(id: "telegram.settings", title: "Telegram", symbol: "paperplane", rows: telegram.settings))
            }
            connections.rows += [phone] + agents.rows
            return connections
        }
        let others = base.face.sections.filter { $0.id != ConnectorReadiness.connectionsSection }
        return (.init(title: base.face.title, line: base.face.line, sections: list + agents.sections + others + telegram.records), base.epoch)
    }

    /// Every file and change the Connectors page reads beyond the connector owner, which refreshes the page itself.
    var connectorsFacePaths: [URL] { telegramFacePaths + phoneFacePaths + agentFacePaths }
    static let connectorsFaceNotifications = [ConnectorFaceChange.PhoneDidChange.name, PhoneSenseHistory.Changed.name] + agentFaceNotifications

    @MainActor func connectorsFaceBody() -> PartFaces.Body {
        { [weak self] item in
            guard let self else { throw PartCallError(code: "connectors_closed", message: "Connectors closed. Open it again.") }
            if item == "iphone.senses-guide" { return PhoneSensesGuide.steps }
            if item.hasPrefix("agent-thread:") { return try await agentThreadDocument(String(item.dropFirst("agent-thread:".count))) }
            guard let snapshot = await pages.snapshots["connectors"] else {
                throw PartCallError(code: "connectors_unread", message: "Connectors has not been read yet. Read Connectors again.")
            }
            guard let face = snapshot.drawnFace else {
                throw snapshot.error ?? PartCallError(code: "connectors_unavailable", message: "Connectors is unavailable. Read Connectors again.")
            }
            let sections = face.sections.compactMap { section -> PartFace.Section? in
                let rows = section.allRows.filter { $0.id == item }
                return rows.isEmpty ? nil : .init(id: section.id, title: section.title, style: section.style, rows: rows)
            }
            guard !sections.isEmpty else {
                throw PartCallError(code: "row_not_in_reading",
                    message: "This Connectors reading does not include that row. Read Connectors again for current rows and any unavailable sections.")
            }
            return PartFace(title: face.title, sections: sections).text(door: true)
        }
    }

    @MainActor public func connectionsVerb(_ verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue {
        let effect: HostVerbEffect
        do {
            if verb == "agent_send" {
                let send = try await agentSend(input, turn: turn)
                return await send()
            }
            guard let prepared = try await prepareConnections(verb, input, turn) else {
                return AppToolExecutor.failure("unknown_verb", "No connections verb is called \(verb).")
            }
            effect = prepared
        } catch { return Self.prepareRefusal(error, verb: verb) }
        do {
            let words = try await effect()
            var reply: [String: JSONValue] = ["status": .string("ok")]
            if let words { reply["detail"] = .string(words) }
            return .object(reply)
        } catch { return Self.connectionsFailure(error, verb: verb) }
    }

    /// The gate's check before any card: the verb's own `prepare`, its effect not run. Nil when every lookup holds.
    @MainActor public func connectionsFence(_ verb: String, input: [String: JSONValue], turn: Turn) async -> JSONValue? {
        do {
            if verb == "agent_send" { _ = try await agentSend(input, turn: turn) }
            else { _ = try await prepareConnections(verb, input, turn) }
            return nil
        } catch { return Self.prepareRefusal(error, verb: verb) }
    }

    @MainActor func prepareConnections(_ verb: String, _ input: [String: JSONValue], _ turn: Turn) async throws -> HostVerbEffect? {
        func text(_ key: String) -> String { JSONValue.trimmedScalarTextOrEmpty(input[key]) }
        let version: Int? = if case .int(let number)? = input["version"] { Int(number) } else { nil }
        switch verb {
        case "provider_choose": return try await chooseProviderFace(group: text("group"), setting: text("setting"), value: input["value"])
        case "provider_sign_in": return try await providerSignIn(text("provider"), renderer: turn[FacePresentationPart.self])
        case "provider_codex_session": return try await answerCodexSession(text("answer"))
        case "connector_connect": return try await connectors.connect(id: text("id"), setup: { [self] in try await connectorSetupTurn(turn) })
        case "connector_forget_secret": return try await connectors.forgetSecret(name: text("name"))
        case "connector_share_folder": return try connectors.shareFolder(renderer: turn[FacePresentationPart.self])
        case "telegram_refresh": return { [self] in try await telegramRefresh() }
        case "telegram_token": return { [self] in try await telegramToken(turn: connectorSetupTurn(turn)) }
        case "telegram_allowlist": return try telegramAllowlist(list: text("list"), value: text("value"))
        case "telegram_allow_chat": return try await telegramAllowChat(text("chat"))
        case "telegram_check_sender": return { [self] in try await telegramCheckSender() }
        case "telegram_choose": return try telegramChoose(setting: text("setting"), value: text("value"))
        case "telegram_voice_setup": return { [self] in try await telegramVoiceSetup() }
        case "pairing_check_delivery": return try pairingCheckDelivery()
        case "pairing_pair": return try pairingPair(text("id"))
        case "pairing_rotate": return try pairingRotate()
        case "pairing_use_here": return try pairingUseHere()
        case "agent_refresh": return { [self] in try await agentsRefresh() }
        case "agent_look": return { [self] in try await agentsLook() }
        case "agent_ask_in_chat": return try agentAskInChat(agent: text("agent"), ask: text("ask"))
        case "agent_grok_paste": return try grokPaste(peer: text("agent"), turn: turn)
        case "agent_grok_bot": return try grokBot(peer: text("agent"), name: text("value"))
        case "capability_check_trust": return try CapabilitiesFace.checkTrust(self, id: text("id"))
        case "connector_dry_run": return try CapabilitiesFace.connectorDryRun(self, id: text("id"))
        case "native_dry_run", "native_run": return try CapabilitiesFace.nativeAction(self, id: text("id"), dryRun: verb == "native_dry_run")
        case "browser_preview": return { [self] in try await CapabilitiesFace.previewBrowser(self) }
        case "browser_cancel": return try CapabilitiesFace.cancelBrowser(self, id: text("id"))
        case "tools_refresh": return { [self] in try await CapabilitiesFace.refreshTools(self) }
        case "sense_switch": return try await CapabilitiesFace.switchSense(id: text("sense_id"), version: version, on: input["value"]?.boolValue,
            byPerson: AppToolExecutor.personDecided(tool: "connections", input: input, turn: turn))
        case "sense_share": return try await CapabilitiesFace.shareSense(self, id: text("sense_id"), version: version)
        case "ability_keep": return try await CapabilitiesFace.keepAbility(self, id: text("id"), version: input["version"]?.stringValue,
            byPerson: PermissionLaw.personDecided(tool: "app", input: ["action": .string("ability.keep"),
                "args": .object(input.filter { $0.key != "verb" && !$0.key.hasPrefix("__") })], turn: turn), turn: turn)
        case "ability_off": return try CapabilitiesFace.switchOffAbility(self, id: text("id"),
            byPerson: PermissionLaw.personDecided(tool: "app", input: ["action": .string("ability.off"),
                "args": .object(input.filter { $0.key != "verb" && !$0.key.hasPrefix("__") })], turn: turn), turn: turn)
        case "skill_build": return try CapabilitiesFace.buildSkill(self)
        default: return nil
        }
    }

    /// A host verb's lookup that threw before its effect ran: the one refusal shape (`ChatToolOutcome.refusedBeforeRunning`), in the
    /// owner's own code and words, for its run and the gate's check alike.
    public static func prepareRefusal(_ error: Error, verb: String) -> JSONValue {
        ChatToolOutcome.refusedBeforeRunning(owner: (error as? QuietArgumentRefusal)?.json ?? connectionsFailure(error, verb: verb))
    }

    static func connectionsFailure(_ error: Error, verb: String) -> JSONValue {
        switch error {
        case let error as ToolFailureError: ChatToolOutcome.failure(error: error, tool: "connections")
        case let error as PartCallError: .object(["status": .string("failed"), "reason": .string(error.code), "detail": .string(error.message)])
        default: .object(["status": .string("failed"), "reason": .string("\(verb)_failed"), "detail": .string(error.localizedDescription)])
        }
    }

    @MainActor private func connectorSetupTurn(_ turn: Turn) async throws -> Turn {
        guard let renderer = turn[FacePresentationPart.self] else { return turn }
        let reply = try await faceActs.call(.readScene, renderer: renderer)
        let scene: SceneReport
        switch reply {
        case .scene(let report): scene = report
        case .failed(let issue), .refused(let issue): throw issue
        case .cancelled: throw CancellationError()
        default: throw FaceWireError.invalidFeedOrder
        }
        guard scene.connection == renderer, scene.mounted, let session = scene.selectedSession, !session.isEmpty else {
            throw PartCallError(code: "conversation_required", message: "Open a chat with me, then choose this again to put its setup card there.")
        }
        guard try await transcripts.list().contains(where: { $0.id == session }) else {
            throw PartCallError(code: "conversation_unknown", message: "That conversation is unavailable. Choose a conversation again.")
        }
        switch try await faceActs.call(.openConversation(session: session, message: nil), renderer: renderer) {
        case .acknowledged: return turn.with(\.session, session)
        case .failed(let issue), .refused(let issue): throw issue
        case .cancelled: throw CancellationError()
        default: throw FaceWireError.invalidFeedOrder
        }
    }
}
