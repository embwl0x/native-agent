import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `AgentPeerContact.swift` | Saved contact identity, routes, session capabilities, Trust switches and connection evidence |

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

    func sessionCapabilities(host: AgentHostRow?) -> [String] {
        guard transport == .mcpHost, ability == nil, let host else { return [] }
        if host.isCodexBridge {
            return ["message", "codex.sessions", "codex.read", "agent.job", "agent.read", "agent.cancel", "codex.queue", "codex.stop"]
        }
        if host.isClaudeCodeLine {
            return ["message", "claude.sessions", "claude.read", "claude.send", "agent.job", "agent.read", "agent.cancel"]
        }
        return []
    }

    func worklog(host: AgentHostRow?) -> URL? {
        guard sessionCapabilities(host: host).contains("claude.sessions"), let path = host?.worklog?.trimmedNonEmpty else { return nil }
        return URL(fileURLWithPath: AgentHostDirectory.expand(path))
    }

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
              let info = try? unsafe PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }
    public var id: String
    public var name: String
    public var who: String?
    var earlierTranscripts: [String]?
    public var handles: [String]?
    public var alsoCalled: [String]?
    public var endpoint: URL
    public var transport: AgentPeerTransport
    public var ability: String?
    public var credentialKey: String?
    public var approvedExecutablePath: String? = nil
    public var conversationLabel: String?
    public var acpWorkingDirectory: String?
    public var acpExecutable: AgentACPExecutable?
    public var hostWorkspace: String?
    public var grokSetup: String?
    public var grokConversation: String?
    public var grokBootstrapConfirmed: Bool?
    public var allowElevation: Bool?
    public var elevationAllowed: Bool { allowElevation == true }
    public var readsDesk: Bool?
    public var lastRead: AgentTableRead?
    public var canReadTable: Bool { [.mcpHost, .acp].contains(transport) && credentialKey == Self.credentialKey(for: id) }
    public var atTable: Bool { (readsDesk == true || elevationAllowed) && canReadTable }

    public func elevationUnavailable(peers: [AgentPeerContact], availability: Result<Bool, ToolFailureError>? = nil) -> ToolFailureError? {
        let available: Bool
        switch availability ?? AgentPeerCredentials.availability(self, reads: AgentPeerCredentials.credentialReads(peers)) {
        case .success(let value): available = value
        case .failure(let failure): return failure
        }
        if credentialKey == Self.credentialKey(for: id),
           available { return nil }
        let repairable = AgentPeerStore.hostRowID(endpoint).flatMap(AgentHostDirectory.row(named:))
            .map { $0.settingsSupported || $0.format == .shellEnvironment } == true && transport == .mcpHost
        return ToolFailureError(AgentPeerCredentials.unavailableDetail, effects: .none,
            owner: "Keychain peer:" + id,
            nextCall: repairable ? ToolFailureError.call("app", ["action": .string("agent.connect"),
                "args": .object(["name": .string("peer:" + id)])]) : nil,
            tap: repairable ? nil : "Agents > \(name) > connect again with the key \(name) gives you")
    }

    public var provenInboundAt: String?
    public var provenOutboundAt: String?
    public var roundTripProof: AgentRoundTripProof?
    public var mcpReturnProof: AgentRoundTripProof?
    var connectionProbe: AgentConnectionProbe?
    public var unavailableAt: String? { didSet { if unavailableAt == nil { unavailableStep = nil } } }
    public var unavailableStep: String?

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

    var names: [String] { [name] + (alsoCalled ?? []) + (handles ?? []) }

    func isCalled(_ text: String) -> Bool {
        (["peer:" + id, id] + names).contains { $0.caseInsensitiveCompare(text) == .orderedSame }
    }

    public static func credentialKey(for id: String) -> String { "agent-peer:\(id)" }

    public var state: AgentPeerContactState {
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
    public var canAnswerBack: Bool { transport != .desktop || readsReplyInWindow }
    public var readsReplyInWindow: Bool { transport == .desktop && AgentPeerStore.desktopBundleID(endpoint) == GrokBotRoute.bundleID }
}
