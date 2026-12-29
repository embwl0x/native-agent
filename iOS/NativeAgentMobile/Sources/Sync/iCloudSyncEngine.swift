import AppIntents
import Foundation
import Observation
import NativeAgentShared
import UserNotifications
// Blueprint: | `iCloudSyncEngine.swift` | Published phone snapshots, pairing lifecycle and delivery clocks |

@MainActor
@Observable
final class iCloudSyncEngine {
    static let shared = iCloudSyncEngine()
    private(set) var pageSessions = FacePageSessions()

    var workOverview: WorkOverview?
    var agentThreads: [String: MobileAgentThread] = [:]
    var agentSent: [String: [MobileAgentLine]] = [:]
    @ObservationIgnored var agentNewest: [String: MobileAgentRow] = [:]
    @ObservationIgnored var agentUnplaced: [String: (id: String, text: String)] = [:]
    var knowledgeGraph: KGEntityResponse?
    var snapshotReadRevisions: [String: Double] = [:]
    var trustPolicy: TrustPolicy?
    private(set) var personality: PersonalityProfile?
    var voicePreference: MobileVoicePreference? {
        didSet {
            if voicePreference != oldValue { VoiceLine.shared.voicePreferenceChanged() }
        }
    }
    private(set) var agentName: String?
    private var snapshotPairing: String?

    static func cachedSnapshotDirectory(in directory: URL, pairing secret: Data?) -> URL {
        directory.appendingPathComponent("pairings", isDirectory: true)
            .appendingPathComponent(AgentNameCache.fingerprint(secret) ?? "unpaired", isDirectory: true)
    }

    func applyPersonality(_ profile: PersonalityProfile, pairing secret: Data?) {
        guard AgentNameCache.fingerprint(secret) != nil, secret == pairingStore?.iCloudPairingSecret else { return }
        let previousName = personality?.name
        personality = profile
        let name = NativeAgentIdentity.displayName(profile.name, fallback: "")
        if !name.isEmpty {
            AgentNameCache.remember(name, pairing: secret)
            agentName = name
        }
        if previousName != profile.name { NativeAgentMobileShortcuts.updateAppShortcutParameters() }
    }

    func invalidateSnapshots(pairing secret: Data?) {
        guard pairingStore?.repairPaused != true else { return }
        let fingerprint = AgentNameCache.fingerprint(secret)
        guard snapshotPairing != fingerprint else { return }
        if let snapshotPairing {
            ActionResponseWaiters.shared.close()
            for words in pageSessions.draftWords {
                ChatStore.shared.leave(ChatDraft(pairing: snapshotPairing, session: ChatStore.nilQueueSessionKey, text: words,
                                                 attachments: [], controls: .defaults))
            }
            pageSessions = FacePageSessions()
            showBadge(0)
        }
        snapshotPairing = fingerprint
        agentName = AgentNameCache.recalled(pairing: secret)
        lifecycleGeneration &+= 1
        refreshInFlight = false
        refreshQueued = false
        if snapshotDir != nil {
            snapshotDir = cloudKitSnapshotCacheDirectory(pairing: secret)
        }
        workOverview = nil
        agentThreads = [:]
        agentSent = [:]
        agentNewest = [:]
        agentUnplaced = [:]
        PhoneTurnActivity.shared.workCorrelations = [:]
        graphRead.write { knowledgeGraph = nil }
        snapshotReadRevisions = [:]
        snapshotHealth = [:]
        availableSettingsFields = []
        trustRead.write { trustPolicy = nil }
        personalityRead.write {
            personality = nil
        }
        voicePreference = nil
        helpersSnapshot = nil
        surfaceLayout = nil
        healthRead.write { health = nil }
        organismLivingStatus = nil
        runs = []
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
    func showBadge(_ count: Int) {
        Task {
            do { try await UNUserNotificationCenter.current().setBadgeCount(count) }
            catch { NSLog("[Activity] badge update failed: %@", error.localizedDescription) }
        }
    }
    var sessions: [ChatSession] { ConversationShelf.shared.sessions }
    var helpersSnapshot: MobileHelpersSnapshot?
    var surfaceLayout: SurfaceLayoutAvailability?
    var sessionNavigation: ChatSessionNavigation? { ConversationShelf.shared.navigation }
    var chatAnchor: ConversationAnchorPin? { sessionNavigation?.anchor }
    var availableChatAnchorID: String? {
        guard let id = chatAnchor?.cleanSessionId,
              sessions.contains(where: { $0.id == id && $0.archived != true }) else { return nil }
        return id
    }
    var health: RuntimeHealth?
    var organismLivingStatus: OrganismLivingStatusFile?
    var runs: [RunRecord] = []
    var providers: [ProviderInfo] = []
    var surfaceModels: [String: NAProviderSurfaceSelection] = [:]
    var surfaceModelRevisions: [String: Double] = [:]
    var approvals: [ApprovalRequest] = []
    var inboxItems: [InboxItemRecord] = []
    let faces = PhonePages()
    var turnSummaries: TurnSummaryFile?
    var lastSyncAt: Date?
    var foregroundSnapshotGroup: NAMobileSnapshotGroup?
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

    var lastTransportDeliveryAt: Date? { groupTransportDeliveryAt.values.max() }

    func clearConnectionDeliveryHistory() {
        groupTransportDeliveryAt = [:]
        UserDefaults.standard.removeObject(forKey: Self.groupDeliveryDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.groupDeliveryPairingDefaultsKey)
    }

    func noteTransportDelivery(at date: Date = Date(), groups: Set<NAMobileSnapshotGroup>) {
        guard let pairing = AgentNameCache.fingerprint(pairingStore?.iCloudPairingSecret) else { return }
        for group in groups { groupTransportDeliveryAt[group.rawValue] = date }
        UserDefaults.standard.set(groupTransportDeliveryAt, forKey: Self.groupDeliveryDefaultsKey)
        UserDefaults.standard.set(pairing, forKey: Self.groupDeliveryPairingDefaultsKey)
    }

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
    var staleSnapshotGroups: [String: String] = [:]
    var cloudKitCatchUpIncomplete = false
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
    var approvalsSnapshotLoaded = false

    var agentDisplayName: String {
        displayName(fallback: "NativeAgent")
    }

    func displayName(fallback: String) -> String { NativeAgentIdentity.displayName(agentName, fallback: fallback) }


    var snapshotDir: URL?
    @ObservationIgnored var mailboxOpening: Task<Void, any Error>?
    var responsesDir: URL?
    var transactionDir: URL?
    var refreshInFlight = false
    var refreshQueued = false
    var lifecycleGeneration: UInt64 = 0
    @ObservationIgnored let snapshotRead = LatestRead()
    @ObservationIgnored let organismRead = LatestRead()
    @ObservationIgnored let runsRead = LatestRead()
    @ObservationIgnored let helpersRead = LatestRead()
    @ObservationIgnored let summariesRead = LatestRead()
    @ObservationIgnored let stalenessRead = LatestRead()
    @ObservationIgnored let workActivityRead = LatestRead()
    @ObservationIgnored let catalogRead = LatestRead()
    @ObservationIgnored let telegramRead = LatestRead()
    @ObservationIgnored let trustRead = LatestRead()
    @ObservationIgnored let personalityRead = LatestRead()
    @ObservationIgnored let connectorsRead = LatestRead()
    @ObservationIgnored let healthRead = LatestRead()
    var snapshotHealth: [String: SnapshotReadHealth] = [:]
    var availableSettingsFields: Set<SettingsSnapshotRefreshOutcome.Field> = []
    @ObservationIgnored let memoryRead = LatestRead()
    @ObservationIgnored let inboxRead = LatestRead()
    @ObservationIgnored let deskRead = LatestRead()
    @ObservationIgnored let graphRead = LatestRead()
    @ObservationIgnored let approvalsRead = LatestRead()
    var pairingStore: PairingStore? {
        didSet {
            ChatStore.shared.pairingDidChange()
            guard pairingStore?.material != .unavailable else { return }
            invalidateSnapshots(pairing: pairingStore?.iCloudPairingSecret)
        }
    }

    @ObservationIgnored var uncertainStops: [String: Date] = [:]
    @ObservationIgnored var checkingStops = false
    var sendingTransactions: Set<String> = []

    init(personality: PersonalityProfile? = nil) { self.personality = personality }
}
