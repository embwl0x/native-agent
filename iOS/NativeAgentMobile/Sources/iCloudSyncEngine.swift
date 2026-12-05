import AppIntents
import Foundation
import Observation
import NativeAgentShared
// Blueprint: | `iCloudSyncEngine.swift` | Published phone snapshots, pairing lifecycle and delivery clocks |

@MainActor
@Observable
final class iCloudSyncEngine {
    static let shared = iCloudSyncEngine()
    let pageSessions = FacePageSessions()


    var workOverview: WorkOverview?
    var agentThreads: [String: MobileAgentThread] = [:]
    var skills: [SkillManifestEntry] = []
    var tools: [MobileToolCatalogRecord] = []
    var knowledgeGraph: KGEntityResponse?
    var memoryProposals: [MemoryProposalRecord] = []
    var snapshotReadRevisions: [String: Double] = [:]
    var trustPolicy: TrustPolicy?
    private(set) var personality: PersonalityProfile?
    var voicePreference: MobileVoicePreference?
    private var personalityPairing: String?
    private var snapshotPairing: String?

    /// Bind CloudKit cache bytes to one pairing; never adopt unscoped files across pairing changes or relaunch.
    static func cachedSnapshotDirectory(in directory: URL, pairing secret: Data?) -> URL {
        directory.appendingPathComponent("pairings", isDirectory: true)
            .appendingPathComponent(AgentNameCache.fingerprint(secret) ?? "unpaired", isDirectory: true)
    }

    func applyPersonality(_ profile: PersonalityProfile, pairing secret: Data?) {
        guard let fingerprint = AgentNameCache.fingerprint(secret),
              secret == pairingStore?.iCloudPairingSecret else { return }
        let previousName = personality?.name
        personalityPairing = fingerprint
        personality = profile
        let name = NativeAgentIdentity.displayName(profile.name, fallback: "")
        if !name.isEmpty { AgentNameCache.remember(name, pairing: secret) }
        if previousName != profile.name { NativeAgentMobileShortcuts.updateAppShortcutParameters() }
    }

    func invalidateSnapshots(pairing secret: Data?) {
        let fingerprint = AgentNameCache.fingerprint(secret)
        guard snapshotPairing != fingerprint else { return }
        snapshotPairing = fingerprint
        if fingerprint == nil { AgentNameCache.forget() }
        else { _ = AgentNameCache.name(pairing: secret) }
        lifecycleGeneration &+= 1
        refreshInFlight = false
        refreshQueued = false
        if snapshotDir != nil {
            snapshotDir = cloudKitSnapshotCacheDirectory(pairing: secret)
        }
        workOverview = nil
        faces = [:]
        agentThreads = [:]
        PhoneTurnActivity.shared.workCorrelations = [:]
        skills = []
        tools = []
        knowledgeGraph = nil
        memoryProposals = []
        snapshotReadRevisions = [:]
        snapshotHealth = [:]
        trustRead.write { trustPolicy = nil }
        personalityPairing = nil
        personality = nil
        voicePreference = nil
        sessions = []
        helpersSnapshot = nil
        surfaceLayout = nil
        sessionNavigation = nil
        chatTranscripts = [:]
        health = nil
        organismLivingStatus = nil
        runs = []
        connectors = []
        telegram = nil
        providers = []
        surfaceModels = [:]
        surfaceModelRevisions = [:]
        approvals = []
        inboxItems = []
        turnSummaries = nil
        lastSyncAt = nil
        groupTransportDeliveryAt = Self.loadGroupDeliveryClocks(pairing: fingerprint)
        staleSnapshotGroups = [:]
        cloudKitCatchUpIncomplete = false
        cloudKitCatchUpFailure = nil
        syncError = nil
        inboxSnapshotLoaded = false
        approvalsSnapshotLoaded = false
        NativeAgentMobileShortcuts.updateAppShortcutParameters()
    }
    var sessions: [ChatSession] = []
    var helpersSnapshot: MobileHelpersSnapshot?
    var surfaceLayout: SurfaceLayoutAvailability?
    var sessionNavigation: ChatSessionNavigation?
    var pinnedChatSessions: [ChatSession] { sessionNavigation?.rows.filter(\.isPinned).map(\.session) ?? [] }
    var chatAnchor: ConversationAnchorPin? { sessionNavigation?.anchor }
    var availableChatAnchorID: String? {
        guard let id = chatAnchor?.cleanSessionId,
              sessions.contains(where: { $0.id == id && $0.archived != true }) else { return nil }
        return id
    }
    var chatTranscripts: [String: PublishedTranscript] = [:]
    var health: RuntimeHealth?
    var organismLivingStatus: OrganismLivingStatusFile?
    var runs: [RunRecord] = []
    var connectors: [MobileConnectorSnapshot] = []
    var telegram: MobileTelegramSnapshot?
    var providers: [ProviderInfo] = []
    var surfaceModels: [String: NAProviderSurfaceSelection] = [:]
    var surfaceModelRevisions: [String: Double] = [:]
    var approvals: [ApprovalRequest] = []
    var inboxItems: [InboxItemRecord] = []
    var faces: [String: PartFaceSnapshot] = [:]
    var turnSummaries: TurnSummaryFile?
    var lastSyncAt: Date?
    var foregroundSnapshotGroup: NAMobileSnapshotGroup = .chat
    /// Track delivery by NAMobileSnapshotGroup.rawValue; lastSyncAt is only a local cache-read time.
    var groupTransportDeliveryAt: [String: Date] = [:]

    private static let groupDeliveryDefaultsKey = "na.sync.groupTransportDeliveryAt.v1"
    private static let groupDeliveryPairingDefaultsKey = "na.sync.groupTransportDeliveryAt.pairing"

    private static func loadGroupDeliveryClocks(pairing: String?) -> [String: Date] {
        guard let pairing,
              UserDefaults.standard.string(forKey: groupDeliveryPairingDefaultsKey) == pairing,
              let stored = UserDefaults.standard.dictionary(forKey: groupDeliveryDefaultsKey) as? [String: Date]
        else { return [:] }
        return stored
    }

    /// Use newest cross-group delivery only for connection-wide surfaces; individual screens need their own groups.
    var lastTransportDeliveryAt: Date? { groupTransportDeliveryAt.values.max() }

    func clearConnectionDeliveryHistory() {
        groupTransportDeliveryAt = [:]
        UserDefaults.standard.removeObject(forKey: Self.groupDeliveryDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.groupDeliveryPairingDefaultsKey)
    }

    /// Renew delivery clocks only from transport arrival and only for groups whose read succeeded.
    func noteTransportDelivery(at date: Date = Date(), groups: Set<NAMobileSnapshotGroup>) {
        guard let pairing = AgentNameCache.fingerprint(pairingStore?.iCloudPairingSecret) else { return }
        for group in groups { groupTransportDeliveryAt[group.rawValue] = date }
        UserDefaults.standard.set(groupTransportDeliveryAt, forKey: Self.groupDeliveryDefaultsKey)
        UserDefaults.standard.set(pairing, forKey: Self.groupDeliveryPairingDefaultsKey)
    }

    /// Use the oldest mapped input for screen freshness; unmapped/connection-wide callers use newest cross-group delivery.
    func transportDeliveryAt(screenGroup: String?) -> Date? {
        let groups = Self.deliveryGroups(forScreenGroup: screenGroup)
        guard !groups.isEmpty else { return lastTransportDeliveryAt }
        var oldest: Date?
        for group in groups {
            guard let at = groupTransportDeliveryAt[group.rawValue] else { return nil }
            oldest = min(oldest ?? at, at)
        }
        return oldest
    }

    static func deliveryGroups(forScreenGroup name: String?) -> Set<NAMobileSnapshotGroup> {
        guard let name, !name.isEmpty else { return [] }
        return NAMobileSnapshotGroup.groups(containingAny: ["\(name).json"])
    }
    /// Group → reason the Mac could not rebuild it; these rows remain stale regardless of sync time.
    var staleSnapshotGroups: [String: String] = [:]
    /// Coalesced/partial catch-up remains owed until a complete remote pull and successful cache refresh.
    var cloudKitCatchUpIncomplete = false
    /// Retain the completed read's cause until catch-up succeeds or the connection is reset.
    var cloudKitCatchUpFailure: DeviceSyncError?
    private var snapshotSyncError: String?
    var syncError: String? {
        get {
            let catchUpError = cloudKitCatchUpFailure.map { "Mac updates could not be read: \($0.localizedDescription)" }
            let errors = [snapshotSyncError, catchUpError].compactMap { $0 }
            return errors.isEmpty ? nil : errors.joined(separator: "\n")
        }
        set { snapshotSyncError = newValue }
    }
    var inboxSnapshotLoaded = false
    /// Track queue arrival independently: provider updates advance lastSyncAt without proving empty queues were ever read.
    var approvalsSnapshotLoaded = false

    var agentDisplayName: String {
        displayName(fallback: "NativeAgent")
    }

    func displayName(fallback: String) -> String {
        let secret = pairingStore?.iCloudPairingSecret
        let lastKnown = AgentNameCache.name(pairing: secret)
        let currentName = personalityPairing == AgentNameCache.fingerprint(secret) ? personality?.name : nil
        return NativeAgentIdentity.displayName(currentName, fallback: NativeAgentIdentity.displayName(lastKnown, fallback: fallback))
    }


    var snapshotDir: URL?
    var responsesDir: URL?
    var transactionDir: URL?
    var isSetUp = false
    var refreshInFlight = false
    var refreshQueued = false
    /// Invalidates reads/cache writes across teardown or transport root changes.
    var lifecycleGeneration: UInt64 = 0
    @ObservationIgnored let snapshotRead = LatestRead()
    @ObservationIgnored let organismRead = LatestRead()
    @ObservationIgnored let telegramRead = LatestRead()
    @ObservationIgnored let trustRead = LatestRead()
    var snapshotHealth: [String: SnapshotReadHealth] = [:]
    @ObservationIgnored let memoryRead = LatestRead()
    @ObservationIgnored let inboxRead = LatestRead()
    @ObservationIgnored let deskRead = LatestRead()
    @ObservationIgnored let facesRead = LatestRead()
    @ObservationIgnored let approvalsRead = LatestRead()
    @ObservationIgnored let transcriptsRead = LatestRead()
    @ObservationIgnored let sessionListRead = LatestRead()
    var pairingStore: PairingStore? {
        didSet { invalidateSnapshots(pairing: pairingStore?.iCloudPairingSecret) }
    }

    // Serialize transaction admission on MainActor; independent actions including Stop may overlap. Repair never waits on them.
    var sendingTransactions: Set<String> = []

    // Ledger persistence is part of send acceptance; bound synchronous coordinated-I/O waits before releasing send ownership.

    init(personality: PersonalityProfile? = nil) { self.personality = personality }
}
