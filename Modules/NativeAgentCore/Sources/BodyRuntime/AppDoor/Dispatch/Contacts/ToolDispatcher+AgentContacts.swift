import MacNerves
import SenseCore
import AppKit
import Foundation
import NativeAgentShared
import DeskCore
import NativeAgentCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `ToolDispatcher+AgentContacts.swift` | Discover and configure contacts, reading back to the last answer for a roster and the full history for a named connection |

extension ToolDispatcher {
    public static func closeACPConnections() async { await AgentACPConnections.shared.closeAll() }

    func impl_agent_contacts(context: ActionContext, args: AgentContactsArgs) async throws -> JSONValue {
        try AgentRecipeStore.requireAvailable()
        try Self.peerKeys(context.transportMetadata, allowed: ["__session_id"])
        let store = AgentPeerStore(dataRoot: dataRoot)
        let invocation = context.invocation, turn = context.turn, surface = context.surface
        var named: String?
        var refresh = false
        switch args.discover {
        case nil, .bool(false)?: break
        case .bool(true)?: refresh = true
        case .string(let text)?:
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.lowercased() == "true" { refresh = true }
            else if !text.isEmpty, text.lowercased() != "false" { named = text }
        }
        let roster = try store.rosterIfPresent()
        let allPeers = roster?.peers ?? []
        let reference = named?.lowercased()
        let peerID = reference?.hasPrefix("peer:") == true
        let exact = peerID || reference?.hasPrefix("bot:") == true
        func matches(_ handle: String, _ name: String) -> Bool {
            guard let named else { return true }
            if exact { return handle.lowercased() == reference }
            return handle.split(separator: ":").last.map(String.init) == reference || name.caseInsensitiveCompare(named) == .orderedSame
        }
        var peers = allPeers.filter { peer in matches("peer:" + peer.id, peer.name)
            || !exact && named.map { name in (peer.handles ?? []).contains { $0.caseInsensitiveCompare(name) == .orderedSame } } == true }
        let allBots = try peerID ? [] : BotDefinitionStore(dataRoot: dataRoot).list()
        var bots = allBots.filter { matches("bot:" + $0.id.uuidString.lowercased(), $0.name) }
        let savedMatch = named != nil && (!peers.isEmpty || !bots.isEmpty)
        if exact && !savedMatch {
            return try AgentContactList(contacts: [], detail: "I couldn’t find that saved ID. Read agent.contacts for current IDs.").answer(status: "not_found")
        }
        if !savedMatch {
            peers = allPeers
            bots = allBots
            refresh = refresh || named != nil
        }
        let recipes = roster?.recipes ?? AgentRecipeStore.snapshot()
        if peers.contains(where: { ChatGPTDotIPCTransport.owns($0, recipes: recipes) }) { _ = await chatGPTDotReadiness() }
        let dot = dotTransport?.snapshot ?? ChatGPTDotIPCTransport.snapshot(at: dataRoot)
        let view: AgentContactEntry.View = args.details != true ? .summary : (savedMatch ? .connection : .roster)
        var contacts = try contactRows(invocation: invocation, allPeers: allPeers, peers: peers, bots: bots, recipes: recipes,
            dot: dot, view: view, matches: matches)
        let connected = Set(peers.compactMap { AgentPeerStore.hostRowID($0.endpoint, recipes: recipes) })
        var launch: AgentPeerDiscovery.Launch?
        if refresh, !savedMatch {
            launch = .refused("running a found program needs this app's Full Mac file access on this surface")
            if usesCanonicalBody, try await fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed {
                let origin = SecurityOriginContext.currentTurn(turn: turn, surface: surface)
                launch = await Self.agentProgramLaunch(SecurityCenter(dataRoot: dataRoot)
                    .drivenAgentLaunchPermission(origin: origin, turn: turn), dataRoot: dataRoot).launch
            }
        }
        let found = savedMatch ? [] : await AgentDiscoverySession.shared.candidates(refresh: refresh, launch: launch, dataRoot: dataRoot)
        let twins = found.compactMap { candidate -> (AgentDiscoveryCandidate, AgentPeerContact)? in
            guard candidate.hostID == nil, candidate.confirmedTransport == .acp,
                  let contact = peers.first(where: { Self.sameAgent($0.name, candidate.name) }) else { return nil }
            return (candidate, contact)
        }
        contacts += found.filter { candidate in
            if twins.contains(where: { $0.0 == candidate }) { return false }
            if let host = candidate.hostID {
                return recipes.hostsByID[host]?.requiresWorkspace == true || !connected.contains(host)
            }
            return !peers.contains { $0.endpoint == candidate.cardURL || $0.endpoint == candidate.endpoint }
        }.map { $0.projection(recipes: recipes) }
        var note: String?
        if let named, !savedMatch {
            let hits = contacts.filter {
                guard case .object(let row) = $0 else { return false }
                if row["agent"] == .string(named) { return true }
                if case .string(let name)? = row["name"] { return name.localizedCaseInsensitiveContains(named) }
                return false
            }
            if hits.isEmpty { note = "No contact matches '\(named)'; all \(contacts.count) below." } else { contacts = hits }
        }
        let history = view == .connection && !peers.isEmpty
        let records = try history ? AgentConversationStore(dataRoot: dataRoot).records() : []
        contacts = readContactHistory(contacts, peers: allPeers, bots: bots, records: records, recipes: recipes, dot: dot, details: history)
        let entries = try contacts.compactMap(\.objectValue).map { try AgentContactEntry($0, view: view) }
        var detail = "Last answered comes from the thread and does not prove availability now."
        switch view {
        case .summary: detail += " Use details:true for reach and Trust."
        case .roster: detail += " For each peer’s connections and last exchange use details:true with discover set to its agent ID."
        case .connection: break
        }
        var listed = AgentContactList(contacts: entries, detail: detail, note: note)
        if !savedMatch {
            let ran: String = switch launch {
            case nil: refresh
                ? """
                    Found programs were read (signature bytes, settings files, agent cards), not run; agent.contacts {discover: true} runs each \
                    one's --help and initialize.
                    """
                : "Listed from the last discovery; nothing was read or run now."
            case .refused(let why)?: "Found programs were read, not run: \(why)."
            case .run?: """
                Each found program's --help and initialize ran under the rule a send to it uses: Full Mac as is, otherwise the builder sandbox \
                (scrubbed environment, a temporary folder, stdin closed).
                """
            }
            let doors = twins.map { "\($0.0.name) is another door for \($0.1.name), already a contact" }
            listed.discovery = ran + (doors.isEmpty ? "" : " " + doors.joined(separator: "; ") + ".")
        }
        return try listed.answer(status: "ok")
    }
    private func contactRows(invocation: ChatToolInvocation, allPeers: [AgentPeerContact], peers: [AgentPeerContact],
                             bots: [BotDefinition], recipes: AgentRecipeStore.Snapshot, dot: ChatGPTDotIPCTransport.Snapshot,
                             view: AgentContactEntry.View, matches: (String, String) -> Bool) throws -> [JSONValue] {
        var contacts = Self.agentLaneContacts(peers: allPeers, selectedPeers: peers, dot: dot, recipes: recipes, view: view)
        if let door = invocation.helperDoor, matches(door.name, door.name) {
            contacts.append(.object(["agent": .string(door.name), "name": .string(door.name),
                "state": .string("available"), "supports_new_conversation": .bool(false), "conversation_id": .string(door.conversationID)]))
        }
        let health: [String: AgentLocalHealth] = try contacts.isEmpty ? [:] : AgentContactHealth.read(dataRoot: dataRoot, peers: allPeers, recipes: recipes)
        contacts = contacts.map { value in
            guard case .object(var row) = value, case .string(let agent)? = row["agent"], let observed = health[agent] else { return value }
            row["reply_path"] = observed.projection
            if let presence = observed.presenceStatus {
                row["presence"] = .object(["status": .string(presence), "detail": .string(observed.presenceDetail ?? "")])
            }
            if row["state"] != .string("unavailable"), observed.brokenSince != nil || ["unverified", "not_reached"].contains(observed.replyStatus) {
                row["state"] = .string(observed.replyStatus)
                row["state_detail"] = .string(observed.problem ?? observed.replyDetail)
            }
            return .object(row)
        }
        contacts += bots.map {
            .object(["agent": .string("bot:" + $0.id.uuidString.lowercased()), "name": .string($0.name),
                     "state": .string($0.paused ? "paused" : "not_checked"),
                     "kind": .string("bot"), "paused": .bool($0.paused), "readiness": .string("not_checked"),
                     "supports_new_conversation": .bool(false),
                     "capabilities": .array([.string("message"), .string("read")]), "read_inputs": .array([])])
        }
        return contacts
    }
    private func readContactHistory(_ contacts: [JSONValue], peers: [AgentPeerContact], bots: [BotDefinition],
                                    records: [AgentConversationRecord], recipes: AgentRecipeStore.Snapshot,
                                    dot: ChatGPTDotIPCTransport.Snapshot, details: Bool) -> [JSONValue] {
        let identity = AgentContactIdentity(contacts: peers)
        lazy var transcripts = Result {
            try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, archived: ChatSessionRetention.archivedTranscripts(dataRoot: dataRoot))
        }
        lazy var botHistory: Result<[UUID: [ShelfEntry]], Error> = Result {
            if bots.isEmpty { return [:] }
            return try ShelfStore(dataRoot: dataRoot).entriesByBot()
        }
        return contacts.map { value in
            guard case .object(var row) = value else { return value }
            let agent = row["agent"]?.stringValue ?? ""
            let owner = agent.hasPrefix("peer:") ? String(agent.dropFirst(5)) : nil
            let peer = details ? owner.flatMap { id in peers.first(where: { $0.id == id }) } : nil
            do {
                let answered: Date?
                var undated = false
                if let owner {
                    let lines = if details {
                        try ContactThread.mergedLines(dataRoot: dataRoot, owner: owner, identity: identity, transcripts: transcripts.get())
                    } else {
                        try ContactThread.newestPage(of: 1, dataRoot: dataRoot, owner: owner, reaching: [], identity: identity,
                            transcripts: transcripts.get(), counting: { !$0.mine }).lines
                    }
                    let answer = lines.last { !$0.mine }
                    answered = answer?.date
                    undated = answer != nil && answered == nil
                    if let peer, let last = AgentConversationStore.lastExchange(in: lines, peer: peer, records: records, recipes: recipes, dot: dot, root: dataRoot) {
                        row["last_exchange"] = .string(last.summary)
                        if let replyState = last.replyState { row["reply_state"] = replyState }
                        row["retained_exchanges"] = .int(Int64(last.count))
                    }
                } else if agent.hasPrefix("bot:"), let id = UUID(uuidString: String(agent.dropFirst(4))) {
                    answered = try botHistory.get()[id]?.last(where: {
                        !$0.actualReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    })?.runAt
                } else { answered = nil }
                row["last_answered"] = answered.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null
                if owner != nil, row["state"] == .string("connected") {
                    row["state"] = .string(answered == nil && !undated ? "set up" : "answered")
                    row["state_detail"] = answered == nil
                        ? .string(undated ? "The answer has no recorded time." : "No answer in this thread.") : nil
                }
            } catch {
                row["last_answered"] = .null
                row["state"] = .string("history_unavailable")
                row["state_detail"] = .string(error.localizedDescription)
            }
            if row["state"] != .string("history_unavailable"), row["state"] != .string("unavailable"),
               row["presence"]?.objectValue?["status"] == .string("waiting") {
                row["state"] = .string("waiting")
            }
            return .object(row)
        }
    }
    func impl_agent_connect(context: ActionContext, args: AgentConnectArgs) async throws -> JSONValue {
        try AgentRecipeStore.requireAvailable()
        try Self.peerKeys(context.transportMetadata, allowed: ["__session_id"])
        let turn = context.turn, invocation = context.invocation, surface = context.surface
        let store = AgentPeerStore(dataRoot: dataRoot)
        _ = try store.list()
        let name = try Self.peerString(args.name, "name", max: 480)!
        if let ability = args.ability {
            guard Set(args.wire.keys).isSubset(of: ["name", "ability", "executable_path"]) else {
                throw AgentCommunicationError.invalid(.fieldsConflict, "ability takes a saved contact's name only")
            }
            return try routeContact(name, ability: ability, store: store)
        }
        let workspace = try Self.peerString(args.workspace, "workspace", max: 4096, required: false)
        let transportName = try Self.peerString(args.transport, "transport", max: 32, required: false) ?? "auto"
        if args.disconnect == true {
            guard args.endpoint == nil, args.bearerToken == nil, args.appBundleID == nil else {
                throw AgentCommunicationError.invalid(.fieldsConflict, "disconnect takes a name only")
            }
            return try await hostDisconnect(name: name, store: store)
        }
        if args.endpoint == nil, args.appBundleID == nil, transportName == "auto" {
            let connected = try await hostConnect(turn: turn, invocation: invocation, name: name, workspace: workspace,
                executablePath: try Self.peerString(args.executablePath, "executable_path", max: 4096, required: false), store: store, surface: surface,
                workingDirectory: Self.peerString(args.workingDirectory, "working_directory", max: 4096, required: false),
                conversationLabel: Self.peerString(args.conversationLabel, "conversation_label", max: 480, required: false)?.trimmingCharacters(in: .whitespacesAndNewlines))
            guard args.reopen == true, let row = AgentHostDirectory.row(named: name) else { return connected }
            return await Self.reopenHost(row, after: connected)
        }
        if transportName == "desktop" {
            return try saveDesktopContact(args: args, name: name, store: store)
        }
        return try await saveEndpointContact(invocation: invocation, args: args, name: name, transportName: transportName, store: store)
    }
    private func saveDesktopContact(args: AgentConnectArgs, name: String, store: AgentPeerStore) throws -> JSONValue {
        guard args.bearerToken == nil, args.endpoint == nil else {
            throw AgentCommunicationError.invalid(.fieldsConflict, "desktop contacts use app_bundle_id, not endpoint or credentials")
        }
        let bundle = try Self.peerString(args.appBundleID, "app_bundle_id", max: 255)!
        let label = try Self.peerString(args.conversationLabel, "conversation_label", max: 480, required: false)
        guard let endpoint = URL(string: "app://" + bundle), AgentPeerStore.desktopBundleID(endpoint) == bundle else {
            throw AgentCommunicationError.invalid(.bundleMissing, "exact application bundle identifier required")
        }
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) != nil else {
            throw AgentCommunicationError.invalid(.appNotInstalled, "no installed app has the bundle identifier \(bundle); read the real one from the app before saving")
        }
        if let row = AgentHostDirectory.rows.first(where: { $0.route == .desktopChat && $0.bundleIDs.contains(bundle) }) {
            guard label == nil else {
                throw AgentCommunicationError.invalid(.labelUnsupported, "\(row.displayName) opens a chat of its own for the agent; conversation_label does not apply")
            }
            return try Self.saveDesktopChat(row, endpoint: endpoint, name: name, store: store)
        }
        let proposed = AgentPeerContact(name: name, endpoint: endpoint, transport: .desktop, conversationLabel: label)
        let saved = try store.insertDiscovered(proposed)
        return .object(["status": .string(saved.id == proposed.id ? "configured" : "already_configured"),
            "contact": Self.checkedPeerProjection(saved.id, store: store), "sent": .bool(false), "completed": .bool(false),
            "detail": .string("""
                Saved a desktop interaction target. App availability, recipient identity and delivery require ordinary screen/interact \
                observation. No app interaction or message was performed.\u{20}
                """ + Self.desktopSetupNote)])
    }
    static func saveDesktopChat(_ row: AgentHostRow, endpoint: URL, name: String? = nil, store: AgentPeerStore) throws -> JSONValue {
        let proposed = AgentPeerContact(name: name ?? row.displayName, endpoint: endpoint, transport: .desktopChat)
        let saved = try store.insertDiscovered(proposed)
        let changed = saved.id == proposed.id
        let detail = (changed ? "Saved." : "Already saved.")
            + " Your first message opens your own chat in \(row.displayName). Read its answer with agent.read."
        var result: [String: JSONValue] = ["status": .string(changed ? "configured" : "already_configured"),
            "contact": checkedPeerProjection(saved.id, store: store), "completed": .bool(false), "detail": .string(detail)]
        if name == nil { result["changed"] = .bool(changed) } else { result["sent"] = .bool(false) }
        return .object(result)
    }
    private func saveEndpointContact(invocation: ChatToolInvocation, args: AgentConnectArgs, name: String, transportName: String,
                                     store: AgentPeerStore) async throws -> JSONValue {
        guard args.appBundleID == nil, args.conversationLabel == nil else {
            throw AgentCommunicationError.invalid(.fieldsConflict, "app_bundle_id and conversation_label require desktop transport")
        }
        let address = try Self.peerString(args.endpoint, "endpoint", max: 2048)!
        guard var endpoint = URL(string: address), transportName == "auto" || AgentPeerTransport(rawValue: transportName) != nil else {
            throw AgentCommunicationError.invalid(.endpointInvalid, "endpoint or transport")
        }
        let token = try Self.peerString(args.bearerToken, "bearer_token", max: 8192, required: false)
        guard transportName != "acp", transportName != "mcpHost" else {
            throw AgentCommunicationError.invalid(.connectByName, "Connect this installed agent by name so it gets its own key.")
        }
        guard token == nil || usesCanonicalBody else {
            throw AgentCommunicationError.invalid(.credentialsUnavailable, "peer credentials are unavailable outside the canonical app")
        }
        var transport = AgentPeerTransport(rawValue: transportName) ?? .a2a
        var discovery: JSONValue?
        if transportName == "auto" {
            try AgentPeerStore.validate(AgentPeerContact(name: name, endpoint: endpoint, transport: transport))
            let result = try await AgentPeerDiscovery.resolve(conversation: invocation.conversation, endpoint, bearerToken: token)
            guard let detected = result.transport, let resolved = result.endpoint else {
                return Self.peerRedact(result.evidence, token: token)
            }
            endpoint = resolved; transport = detected; discovery = result.evidence
            let matches = try store.list().filter { $0.endpoint == endpoint && $0.transport == transport }
            guard matches.count <= 1 else {
                return .object(["status": .string("needs_setup"), "detail": .string("""
                    Multiple existing contacts use this endpoint and transport. Resolve the ambiguous identity before connecting; nothing was \
                    changed.
                    """)])
            }
            if let existing = matches.first {
                return Self.peerRedact(.object(["status": .string(token == nil ? "already_configured" : "needs_setup"),
                    "contact": Self.checkedPeerProjection(existing.id, store: store), "discovery": discovery!,
                    "detail": .string(token == nil ? """
                        Reused the existing contact without changing its identity or credentials. No message sent.
                        """ : """
                        An existing contact already owns this endpoint. Its identity and credentials were preserved; credential replacement \
                        requires explicit setup.
                        """)]), token: token)
            }
        }
        var peer = AgentPeerContact(name: name, endpoint: endpoint, transport: transport)
        if token != nil { peer.credentialKey = AgentPeerContact.credentialKey(for: peer.id) }
        try AgentPeerStore.validate(peer)
        if let token { try AgentPeerCredentials.write(token, peerID: peer.id) }
        do {
            let saved: AgentPeerContact
            if transportName == "auto" { saved = try store.insertDiscovered(peer) }
            else { saved = try store.upsert(peer) }
            if saved.id != peer.id {
                if token != nil { try AgentPeerCredentials.delete(peerID: peer.id) }
                return Self.peerRedact(.object(["status": .string(token == nil ? "already_configured" : "needs_setup"),
                    "contact": Self.checkedPeerProjection(saved.id, store: store),
                    "detail": .string("""
                        A matching contact was installed concurrently. Its identity and credentials were preserved; no message sent.
                        """)]), token: token)
            }
        }
        catch {
            if token != nil {
                do { try AgentPeerCredentials.delete(peerID: peer.id) }
                catch { throw AgentCommunicationError.invalid(.credentialCleanupFailed, "configuration failed and dedicated credential cleanup needs attention") }
            }
            throw error
        }
        var result: [String: JSONValue] = ["status": .string("configured"), "contact": Self.checkedPeerProjection(peer.id, store: store),
            "detail": .string(discovery == nil ? "Saved a contact. No network connection, presence check, or message was performed." : """
                Saved the discovered contact and supported transport. Discovery is not proof of message delivery or authority; no message sent.
                """)]
        if let discovery { result["discovery"] = discovery }
        return Self.peerRedact(.object(result), token: token)
    }

    private func routeContact(_ name: String, ability: DoorStringOrBool, store: AgentPeerStore) throws -> JSONValue {
        let matches = try store.list().filter { "peer:" + $0.id == name || $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard matches.count == 1, let peer = matches.first else {
            throw ToolFailureError("Name one saved contact from agent.contacts, by its name or peer:<id>, to move. Nothing changed.",
                                   argumentPath: "agent", effects: .none)
        }
        var id: String?
        if case .string(let wanted) = ability {
            guard let file = try AbilityStore(dataRoot: dataRoot).read(id: wanted), file.kind == .part else {
                throw ToolFailureError("No ability of yours is named \(wanted); ability.list shows them. Nothing changed.",
                                       argumentPath: "ability", effects: .none)
            }
            id = file.id
        } else if case .bool(true) = ability {
            throw ToolFailureError("ability is one of your abilities' id, or false for the contact's built-in route.", argumentPath: "ability", effects: .none)
        }
        guard let moved = try store.route(peerID: peer.id, ability: id) else { throw AgentCommunicationError.invalid(.notSaved, "This contact is no longer saved.") }
        return .object(["status": .string("configured"), "contact": Self.checkedPeerProjection(moved.id, store: store),
            "sent": .bool(false), "detail": .string(id.map { """
                \(moved.name) is reached through your ability \($0) from now on: agent.message runs it, and it answers with agent.reply. Its \
                conversation, identity and trust are unchanged.
                """ }
                ?? "\(moved.name) is reached through its built-in route again.")])
    }
}
