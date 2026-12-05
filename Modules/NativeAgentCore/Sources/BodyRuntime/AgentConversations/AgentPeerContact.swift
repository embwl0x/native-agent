import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `AgentPeerContact.swift` | Saved contact identity, routes, Trust switches and connection evidence. |

public struct AgentPeerContact: Codable, Sendable, Equatable {
    var appBundleIDs: [String] {
        if let bundle = AgentPeerStore.desktopBundleID(endpoint) { return [bundle] }
        guard [.grokBot, .desktopChat, .mcpHost].contains(transport) else { return [] }
        return appBundleIDs(recipes: AgentRecipeStore.snapshot())
    }

    func appBundleIDs(recipes: AgentRecipeStore.Snapshot) -> [String] {
        if let bundle = AgentPeerStore.desktopBundleID(endpoint) { return [bundle] }
        guard [.grokBot, .desktopChat, .mcpHost].contains(transport) else { return [] }
        return AgentPeerStore.hostRowID(endpoint, recipes: recipes).flatMap { recipes.hostsByID[$0]?.bundleIDs } ?? []
    }

    public var recipeID: String? { transport == .a2a ? id : AgentPeerStore.hostRowID(endpoint) }

    func recipeID(recipes: AgentRecipeStore.Snapshot) -> String? {
        transport == .a2a ? id : AgentPeerStore.hostRowID(endpoint, recipes: recipes)
    }

    /// Capture the send’s recipe and app version so later changes invalidate proof.
    func stampVersions(_ proof: inout AgentRoundTripProof, recipe: AgentRecipeStore.Recipe?) throws {
        if let recipe {
            proof.recipeVersion = recipe.recipeVersion
            proof.recipeDigest = try recipe.hostDigest
        }
        guard let app = appBundleIDs.compactMap(AgentHostRow.applicationURL).first else { return }
        proof.appVersion = Self.appVersion(at: app.path)
    }

    static func appVersion(at path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }
    /// Stable, canonical lowercase UUID. Names are presentation, never identity.
    public var id: String
    public var name: String
    /// The who this contact is a door of: another contact's id, written only as an explicit association. Absent: this contact is its own who.
    public var who: String?
    public var handles: [String]?
    public var endpoint: URL
    public var transport: AgentPeerTransport
    public var ability: String?
    /// Reference only. Credential values must never enter this document.
    public var credentialKey: String?
    /// Launch only the exact executable disclosed and approved at connection.
    public var approvedExecutablePath: String? = nil
    public var conversationLabel: String?
    public var acpWorkingDirectory: String?
    /// Identity receipt for approvedExecutablePath, never a second launch binding.
    public var acpExecutable: AgentACPExecutable?
    /// Workspace-scoped connections require an explicitly selected folder.
    public var hostWorkspace: String?
    /// Nonsecret setup state. The routine URL and key live only in Keychain.
    public var grokSetup: String?
    public var grokConversation: String?
    /// An unconfirmed submission may already have happened; reconnect must not resend it.
    public var grokBootstrapConfirmed: Bool?
    /// Only the user’s grant may elevate an inbound peer turn; absence is refusal, including self-discovered peers. Keep the optional field absent until
    /// explicitly set so untouched persisted rows remain byte-identical.
    public var allowElevation: Bool?
    public var elevationAllowed: Bool { allowElevation == true }
    public var readsDesk: Bool?
    public var lastRead: AgentTableRead?
    /// The table's one door is the MCP tools a host (`nativeagent-link mcp`) or an ACP session calls with this contact's own key; messaging-only
    /// routes, Grok Bot's reply-scoped key and desktop chats have none.
    public var canReadTable: Bool { [.mcpHost, .acp].contains(transport) && credentialKey == Self.credentialKey(for: id) }
    public var atTable: Bool { (readsDesk == true || elevationAllowed) && canReadTable }

    /// Credential authority owns whether the user’s grant can take effect; unavailable keys cannot imply permission.
    public func elevationUnavailable(peers: [AgentPeerContact], availability: Result<Bool, ToolFailureError>? = nil) -> ToolFailureError? {
        let available: Bool
        switch availability ?? AgentPeerCredentials.availability(self, reads: AgentPeerCredentials.credentialReads(peers)) {
        case .success(let value): available = value
        case .failure(let failure): return failure
        }
        if credentialKey == Self.credentialKey(for: id),
           available { return nil }
        // Only settings-host reconnects mint keys; other routes require the peer’s own credential.
        let repairable = AgentPeerStore.hostRowID(endpoint).flatMap(AgentHostDirectory.row(named:))
            .map { $0.settingsSupported || $0.format == .shellEnvironment } == true && transport == .mcpHost
        return ToolFailureError(AgentPeerCredentials.unavailableDetail, effects: .none,
            owner: "Keychain peer:" + id,
            nextCall: repairable ? ToolFailureError.call("app", ["action": .string("agent.connect"),
                "args": .object(["name": .string("peer:" + id)])]) : nil,
            tap: repairable ? nil : "Agents > \(name) > connect again with the key \(name) gives you")
    }

    /// Only recordProof may stamp actual inbound or outbound messages; configuration alone proves no traffic. Optional evidence preserves untouched persisted
    /// rows byte-for-byte.
    public var provenInboundAt: String?
    public var provenOutboundAt: String?
    public var roundTripProof: AgentRoundTripProof?
    public var mcpReturnProof: AgentRoundTripProof?
    var connectionProbe: AgentConnectionProbe?
    public var unavailableAt: String? { didSet { if unavailableAt == nil { unavailableStep = nil } } }
    public var unavailableStep: String?

    /// This owner checks route proof and startability; contact health owns version and digest freshness.
    public var isReady: Bool {
        if transport == .acp && !canStartTurn { return false }
        guard let proof = roundTripProof ?? mcpReturnProof else { return false }
        return unavailableAt == nil && proof.endpoint == endpoint && proof.credentialKey == credentialKey
    }

    public init(id: String = UUID().uuidString.lowercased(), name: String, endpoint: URL,
                transport: AgentPeerTransport, credentialKey: String? = nil, conversationLabel: String? = nil,
                allowElevation: Bool? = nil, provenInboundAt: String? = nil, provenOutboundAt: String? = nil) {
        self.id = id
        self.name = name
        self.endpoint = endpoint
        self.transport = transport
        self.credentialKey = credentialKey
        self.conversationLabel = conversationLabel
        self.allowElevation = allowElevation
        self.provenInboundAt = provenInboundAt
        self.provenOutboundAt = provenOutboundAt
    }

    public static func credentialKey(for id: String) -> String { "agent-peer:\(id)" }

    public var state: AgentPeerContactState {
        // Inbound credentials prove a contact's return path. ACP routes still need their own completed round-trip proof.
        let inboundContact = transport != .acp && transport != .desktop
            && credentialKey == Self.credentialKey(for: id) && provenInboundAt != nil
        if unavailableAt == nil && (isReady || inboundContact) { return .connected }
        if transport == .desktop { return canAnswerBack ? .setUp : .sendOnly }
        return .setUp
    }

    public var approvedACPExecutable: AgentACPExecutable? {
        guard let receipt = acpExecutable, receipt.path == approvedExecutablePath else { return nil }
        return receipt
    }

    /// Hash the approved program immediately before each Full Mac launch; a changed or missing path is not approved.
    public var verifiedExecutablePath: String? {
        guard let receipt = acpExecutable, (try? receipt.verify()) != nil else { return nil }
        return receipt.path
    }

    public var canStartTurn: Bool {
        canStartTurn(dotAvailable: ChatGPTDotIPCTransport.snapshot(at: PersistenceCore.defaultDataRoot()).available)
    }

    func canStartTurn(dotAvailable: Bool) -> Bool {
        if transport == .acp { return approvedACPExecutable?.isCurrent == true }
        guard transport == .mcpHost else { return true }
        return canStartTurn(dotAvailable: dotAvailable, recipes: AgentRecipeStore.snapshot())
    }

    func canStartTurn(dotAvailable: Bool, recipes: AgentRecipeStore.Snapshot) -> Bool {
        if ChatGPTDotIPCTransport.owns(self, recipes: recipes) { return dotAvailable }
        if transport == .acp { return approvedACPExecutable?.isCurrent == true }
        if transport == .mcpHost {
            return AgentPeerStore.hostRowID(endpoint, recipes: recipes).flatMap { recipes.hostsByID[$0]?.reachedLive } == true
        }
        return true
    }
    /// Desktop answers must be read from the same chat that received the send.
    public var canAnswerBack: Bool { transport != .desktop || readsReplyInWindow }
    public var readsReplyInWindow: Bool { transport == .desktop && AgentPeerStore.desktopBundleID(endpoint) == GrokBotRoute.bundleID }
}
