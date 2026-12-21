import Foundation
import NativeAgentCore
// Blueprint: | `AgentContactRow.swift` | Shared contact health and per-door grants |

public struct AgentContactRow: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let contact: AgentPeerContact?
    public var candidate: AgentDiscoveryCandidate? = nil
    public var primary = true
    public var lastExchange: String?
    public var health: AgentLocalHealth?
    public var credentialAvailable = true
    public var credentialFailure: ToolFailureError?
    public var elevationFailure: ToolFailureError?
    public var state: AgentPeerContactState?

    public var repliesOnly: Bool { repliesOnly(recipes: AgentRecipeStore.snapshot()) }

    func repliesOnly(recipes: AgentRecipeStore.Snapshot) -> Bool {
        let hostID = contact.flatMap { AgentPeerStore.hostRowID($0.endpoint, recipes: recipes) } ?? id
        return recipes.host(named: hostID)?.format == .shellEnvironment
    }

    public var displayName: String { name }

    public var route: String {
        if let contact, contact.transport == .acp {
            return "Route: ACP\nStarts in folder: \(contact.acpWorkingDirectory ?? "Not set")"
                + "\nProgram: \(contact.approvedExecutablePath ?? "Not approved")"
                + "\n\(contact.canStartTurn ? "Can start a turn now" : "Cannot start a turn now · Connect again to approve the program")"
        }
        let recipes = AgentRecipeStore.snapshot()
        let hostID = contact.flatMap { AgentPeerStore.hostRowID($0.endpoint, recipes: recipes) } ?? id
        let host = recipes.hostsByID[hostID]
        if let host {
            if repliesOnly(recipes: recipes) { return host.description }
            if host.isCodexBridge, host.reachedLive, contact?.ability == nil {
                return "Connect once to exchange messages, find local Codex chats, and start or continue work in a chat you choose."
            }
            if host.isClaudeCodeLine, host.reachedLive, contact?.ability == nil {
                return "Connect once to exchange messages, find and read local Claude Code sessions, and send into one that is open."
            }
            if host.route == .grokBot {
                return host.description + " Messages start a routine; its local reply returns here. Grok Bot may ask you to approve each reply command."
            }
            if host.acp != nil {
                return """
                    \(host.description) I can start a conversation with it after you connect.\nRoute: ACP\nConnect to choose its starting folder and \
                    approve the exact program. Cannot start a turn yet.
                    """
            }
            return host.description + " I add myself to its settings so it can message me. "
                + (!host.reachedLive ? "It can message me; I cannot start a conversation with it yet."
                    : "I can start a conversation with it.")
        }
        if let candidate { return candidate.detail + ((candidate.endpoint ?? candidate.cardURL).map { "\nA2A address: " + $0.absoluteString } ?? "") }
        guard let contact else { return "On this Mac" }
        switch contact.transport {
        case .grokBot: return "Grok Bot routine with a local reply helper."
        case .acp: return "Route: ACP"
        case .a2a: return "A2A address: " + contact.endpoint.absoluteString
        case .nativeAgent: return "Direct connection: " + contact.endpoint.absoluteString
        case .desktop: return "Through its app window · " + contact.endpoint.absoluteString
        case .desktopChat: return "Its own chat in the app's window · " + contact.endpoint.absoluteString
        case .mcpHost: return "Settings entry (MCP) · " + contact.endpoint.absoluteString
        }
    }

    public static func rows(peers: [AgentPeerContact], candidates: [AgentDiscoveryCandidate]) -> [Self] {
        rows(peers: peers, candidates: candidates, recipes: AgentRecipeStore.snapshot())
    }

    private static func rows(peers: [AgentPeerContact], candidates: [AgentDiscoveryCandidate], recipes: AgentRecipeStore.Snapshot) -> [Self] {
        let hosts = candidates.filter(\.connectable).compactMap { candidate in
            candidate.hostID.flatMap { recipes.hostsByID[$0] }
        }
        let discovered = candidates.filter { candidate in
            (candidate.cardURL != nil || candidate.draft != nil) && !peers.contains { $0.endpoint == candidate.cardURL || $0.endpoint == candidate.endpoint }
        }.map { Self(id: $0.id, name: $0.name, contact: nil, candidate: $0) }
        let contacts = (rows(peers: peers, installed: hosts, recipes: recipes) + discovered).map { row in
            var row = row
            let hostID = row.contact.flatMap { AgentPeerStore.hostRowID($0.endpoint, recipes: recipes) } ?? row.id
            row.candidate = row.candidate ?? candidates.first { $0.hostID == hostID }
            return row
        }
        return contacts
    }

    public static func rows(peers: [AgentPeerContact], candidates: [AgentDiscoveryCandidate], dataRoot: URL) throws -> [Self] {
        let recipes = AgentRecipeStore.snapshot()
        let identity = try AgentContactIdentity(dataRoot: dataRoot, peers: peers)
        let health = try AgentContactHealth.read(dataRoot: dataRoot, peers: peers, recipes: recipes)
        let all = rows(peers: peers, candidates: candidates, recipes: recipes).map { row in
            var row = row
            row.health = health[row.key]
            return (identity.canonical(row.key), row)
        }
        let folded = Dictionary(grouping: all, by: { $0.0 }).mapValues { doors in
            (candidate: doors.compactMap { $0.1.candidate }.first { $0.setupFailure != nil },
             health: doors.compactMap { $0.1.health }.filter { $0.problem != nil }
                .sorted { $0.isBroken != $1.isBroken ? $0.isBroken : $0.checkedAt > $1.checkedAt }.first)
        }
        var seen: Set<String> = []
        return all.map { canonical, row in
            var row = row
            row.primary = !(row.contact?.who.map { who in peers.contains { $0.id == who } } ?? false)
                && seen.insert(canonical).inserted
            row.candidate = folded[canonical]?.candidate ?? row.candidate
            row.health = folded[canonical]?.health ?? health[canonical] ?? row.health
            return row
        }
    }

    public var key: String { id }

    public static func rows(peers: [AgentPeerContact], installed: [AgentHostRow]) -> [Self] {
        rows(peers: peers, installed: installed, recipes: AgentRecipeStore.snapshot())
    }

    private static func rows(peers: [AgentPeerContact], installed: [AgentHostRow], recipes: AgentRecipeStore.Snapshot) -> [Self] {
        let configured = Set(peers.compactMap { AgentPeerStore.hostRowID($0.endpoint, recipes: recipes) })
        let credentials = AgentPeerCredentials.credentialReads(peers)
        return peers.map { peer in
            let availability = AgentPeerCredentials.availability(peer, reads: credentials)
            let available: Bool
            let failure: ToolFailureError?
            switch availability {
            case .success(let value): available = value; failure = nil
            case .failure(let error): available = false; failure = error
            }
            let who = peers.first { $0.id == peer.who }
            return Self(id: "peer:" + peer.id, name: who.map { $0.name + " · " + peer.name } ?? peer.name, contact: peer,
                        credentialAvailable: available, credentialFailure: failure,
                        elevationFailure: peer.elevationUnavailable(peers: peers, availability: availability),
                        state: available ? peer.state : .unavailable)
        }
            + installed.filter { !configured.contains($0.id) }
                .map { Self(id: $0.id, name: $0.displayName, contact: nil) }
    }

    private var unproven: Bool { health?.current == true && health?.status == "installed" }

    public var pillWord: String {
        if credentialFailure != nil { return "Unavailable" }
        if candidate?.setupFailure != nil { return "Unavailable" }
        if let word = health?.problemWord { return word }
        if let health, AgentLocalHealth.presenceStatuses.contains(health.status) { return health.word ?? "Not checked" }
        if contact != nil && (!credentialAvailable || state == .unavailable || contact?.unavailableAt != nil) { return "Unavailable" }
        if let word = health?.word, contact == nil || health?.problem != nil || unproven { return word }
        guard contact != nil else { return "Not set up" }
        switch state {
        case .connected: return "Connected"
        case .setUp: return "Set up"
        case .listed: return "Listed"
        case .sendOnly: return "Send only"
        case .unavailable, nil: return "Unavailable"
        }
    }

    public var status: String {
        if let failure = credentialFailure { return failure.localizedDescription }
        if let failure = candidate?.setupFailure { return failure }
        if let health, let problem = health.problem { return problem + (health.presenceDetail.map { " · " + $0 } ?? "") }
        if let health, AgentLocalHealth.presenceStatuses.contains(health.status) { return health.detail }
        if credentialAvailable, state != .unavailable, contact?.unavailableAt == nil,
           let said = health?.problem ?? (unproven ? health?.detail : nil) { return said }
        guard let contact else { return "On this Mac · Not set up" }
        let recipes = AgentRecipeStore.snapshot()
        if repliesOnly(recipes: recipes) {
            return !credentialAvailable ? AgentPeerCredentials.unavailableDetail
                : contact.provenInboundAt == nil ? "Replies only · No inbound message checked yet"
                : "Replies only · An inbound message has arrived"
        }
        if contact.transport == .grokBot {
            return contact.grokSetup == "set up" ? "Set up · \(contact.provenInboundAt == nil ? "No answer checked yet" : "A reply has arrived")"
                : contact.grokSetup == "disconnected" ? "Disconnected · Routine cleanup still needed"
                : "Setup needs a secure credential import at Agents → Grok Bot → Routine credentials"
        }
        let keyAvailable = credentialAvailable
        let returnProof = contact.mcpReturnProof.map {
            "\nMCP return path · \($0.endpoint.absoluteString) · Proven \($0.at)"
        } ?? ""
        let unavailable = !keyAvailable ? AgentPeerCredentials.unavailableDetail + "\n"
            : contact.unavailableAt.map { "Unavailable now · " + (contact.unavailableStep.map { $0 + " · " } ?? "") + "Checked \($0)\n" } ?? ""
        if let proof = contact.roundTripProof {
            return unavailable + (keyAvailable && contact.isReady ? "Ready" : "Historical round trip")
                + """
                     · \(contact.transport == .acp ? "ACP round trip" : proof.executable == nil ? "Remote round trip" : "Command-line round trip") · \
                    \(proof.executable ?? proof.endpoint.absoluteString)
                    """
                + " · Version \(proof.version ?? "not reported") · Folder: \(proof.workspace)"
                + " · Sign-in: \(proof.credentialKey == nil ? "connection session" : "saved credential")"
                + " · Proven \(proof.at)" + returnProof
        }
        if contact.mcpReturnProof != nil {
            return unavailable + (keyAvailable && contact.isReady ? "Ready" : "Historical proof") + returnProof
        }
        if !keyAvailable {
            return unavailable + (contact.provenInboundAt.map { "Historical inbound message · \($0)" } ?? "No proven round trip")
        }
        if contact.unavailableAt != nil { return unavailable + "No proven round trip" }
        if contact.provenInboundAt != nil { return "It can reach me · No proven outbound round trip" }
        if contact.transport == .mcpHost,
           let host = AgentPeerStore.hostRowID(contact.endpoint, recipes: recipes),
           recipes.hostsByID[host]?.reachedLive != true {
            return "It can message me; I cannot start a conversation with it yet."
        }
        switch contact.state {
        case .unavailable: return AgentPeerCredentials.unavailableDetail
        case .listed: return "On this Mac · Not set up"
        case .setUp: return lastExchange != nil ? "Set up · No proven round trip" : contact.provenOutboundAt == nil
            ? "Set up · Nothing has crossed yet" : "Set up · Sent a message, no reply yet"
        case .sendOnly: return "Can send · Replies are not connected"
        case .connected:
            return "No proven round trip"
        }
    }

    public enum Action { case connect, disconnect, test }
    public func prompt(_ action: Action) -> String {
        switch action {
        case .connect:
            if let contact { return "Reconnect the existing \(name) contact using agent.connect with name peer:\(contact.id). Keep its conversations. Do not resend an earlier message." }
            return "Connect to \(name)."
        case .disconnect:
            if let contact { return "Disconnect the \(name) agent contact (peer:\(contact.id))." }
            return "Disconnect the \(name) agent contact."
        case .test:
            if let contact { return "Send \(name) (peer:\(contact.id)) a short test message and tell me what it answers." }
            return "Send \(name) a short test message and tell me what it answers."
        }
    }
}
