import MindCore
import AppKit
import Foundation
import Combine
import NativeAgentShared
import NativeAgentCore
import PersistenceCore

// Blueprint: | `MacSyncEngine.swift` | Snapshot/inbox lifecycle state; durable scoped Stop and active phone turns. |


@MainActor
public final class MacSyncEngine: ObservableObject {
    unowned let sync: DeviceSync

    @Published public internal(set) var isActive = false
    @Published public var syncError: String? {
        didSet { if oldValue != syncError { sync.bridge.refreshPhoneConnection() } }
    }

    var snapshotDir: URL?
    var madeDownload: MacSyncActionRouter.MadeDownload?
    var snapshotIntegrityWatcher: FileChangeWatcher?
    var snapshotIntegrityReconcileTask: Task<Void, Never>?
    var snapshotIntegrityReconcileQueued = false
    var snapshotIntegrityFiles: Set<String>? = []
    var snapshotIntegrityRetryRequested = false
    var snapshotIntegrityObservedSkips: [String: String]?
    var presenceBeatRegistrationTask: Task<Void, Never>?
    var presenceBeatRegistrationID = UUID()
    var presenceBeatEvents: AsyncStream<Void>.Continuation?
    var presenceBeatDue: Date?
    var isPresenceAsked = false
    var cognitionSnapshotObservationTask: Task<Void, Never>?
    var helpersSnapshotWatcher: FileChangeWatcher?
    var workActivityObservationTask: Task<Void, Never>?
    var workActivityPublicationTask: Task<Void, Never>?
    var zoneRun: Int?
    var voicePreferenceObserver: NotificationCenter.ObservationToken?
    var chatTurnCompletedObserver: NotificationCenter.ObservationToken?
    var turnSessionsFacePublishedObserver: NSObjectProtocol?
    var connectorsSnapshotWatcher: FileChangeWatcher?
    var connectorHealthState: JSONValue?
    var activeDocsURL: URL?
    var snapshotWriteInFlight = false
    var snapshotsOwed: SnapshotRequest?
    var snapshotsNext: SnapshotRequest?
    var snapshotLifecycleGeneration: UInt64 = 0
    var snapshotFileDigests: [String: SnapshotFileDigest] = [:]
    var processedMsgIds: Set<String> = []
    var processedMsgIdsOrdered: [String] = []

    public enum MacSyncChatCancelOutcome: String, Equatable {
        case cancelled
        case runMismatch
        case noActiveTask
    }

    public enum ICloudChatOutcome: Sendable {
        case undispatched
        case steered(readBy: String)
        case ran(Result<ChatResponse, any Error>, partial: String)
    }

    private var activeChatTasks: [String: [String: Task<ICloudChatOutcome, Never>]] = [:]

    func followChat(_ task: Task<ICloudChatOutcome, Never>, for sessionID: String, message: BridgeMessage,
                    registered: ScopedWaiter) async -> ICloudChatOutcome {
        activeChatTasks[sessionID, default: [:]][message.id] = task
        defer {
            activeChatTasks[sessionID]?[message.id] = nil
            if activeChatTasks[sessionID]?.isEmpty == true { activeChatTasks[sessionID] = nil }
        }
        await settle { await registered.park() }
        await sync.zone.registered(message.id)
        return await task.value
    }

    public func chatRunIDsForControlHandoff(for sessionID: String) -> [String] {
        activeChatTasks[sessionID]?.keys.sorted() ?? []
    }

    public func cancelActiveChatTask(for sessionID: String, runIDs: [String] = []) -> MacSyncChatCancelOutcome {
        let trimmed = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tasks = activeChatTasks[trimmed] else { return .noActiveTask }
        var outcome = MacSyncChatCancelOutcome.runMismatch
        for (run, task) in tasks where runIDs.isEmpty || runIDs.contains(run) {
            task.cancel()
            outcome = .cancelled
        }
        return outcome
    }

    let processedIdsCap = 5000
    var _pairingSecret: Data?
    enum PairingSecretRotation: Equatable { case writing, awaitingVerification }
    var pairingSecretRotation: PairingSecretRotation?
    var pairingSecretRotationInProgress: Bool { pairingSecretRotation != nil }
    init(sync: DeviceSync) {
        self.sync = sync
    }

    enum Folder {
        static let snapshots = "snapshots"
    }
}
