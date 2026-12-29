import Foundation
import Observation
import NativeAgentShared
import UIKit
// Blueprint: | `PairedMacClient.swift` | Pairing, transport and exchange, the one next step for an interrupted conversation, and stopping a turn on the Mac |

@MainActor
@Observable
final class PairedMacClient {
    private let bridge: iCloudBridge
    var lastSeenAt: Date? { bridge.lastMacConfirmationAt }
    @ObservationIgnored private var presenceExpiryTask: Task<Void, Never>?
    private var macContactIsCurrent = false
    @ObservationIgnored private var bridgeChanges: Task<Void, Never>?
    @ObservationIgnored private var pathRestoration: NotificationCenter.ObservationToken?
    private let pathObserver = NetworkPathObserver.shared
    @ObservationIgnored var onNetworkPathRestored: (() -> Void)? {
        didSet {
            guard missedPathRestore, let onNetworkPathRestored else { return }
            missedPathRestore = false
            onNetworkPathRestored()
        }
    }
    @ObservationIgnored private var missedPathRestore = false
    private var isConnecting: Bool { bridge.foregroundCatchUpTask != nil }
    weak var pairingStore: PairingStore?

    init(bridge: iCloudBridge = .shared) {
        self.bridge = bridge
        let changes = Observations { bridge.lastMacConfirmationAt }
        bridgeChanges = Task { [weak self] in
            for await _ in changes {
                guard let self else { return }
                refreshConnection()
            }
        }
        pathRestoration = pathObserver.onConnection { [weak self] restored in
            guard let self else { return }
            guard restored else {
                ChatStore.shared.outgoingCauseEnded(.path)
                return
            }
            bridge.setup()
            bridge.startForegroundReceiving(reconnecting: true)
            if let handler = self.onNetworkPathRestored { handler() }
            else { self.missedPathRestore = true }
        }
        refreshConnection()
    }

    deinit {
        bridgeChanges?.cancel()
        presenceExpiryTask?.cancel()
    }

    private var pairingFact: NAPhoneConnection.Fact {
        guard let pairingStore, pairingStore.isICloudSigned else {
            return .init(.waiting, AliveConnection.unpaired, owner: .personOnPhone,
                         lever: "Tap Pair with Mac, with NativeAgent open on your Mac.")
        }
        if pairingStore.isRepairingConnection {
            return .init(.waiting, "Repairing the connection\u{2026}")
        }
        let mac = PhoneHand.shared.macName ?? "your Mac"
        let last = pairingStore.isICloudPaired ? "Last known pairing with " + mac + ". " : ""
        guard let reading = bridge.macPairingKey, reading.phoneKey == pairingStore.iCloudPairingSecret else {
            return .init(.waiting, last + "Waiting to read your Mac’s pairing key", owner: .network,
                         lever: "Refresh the connection to read your Mac's current key.")
        }
        if let recordKey = reading.recordKey, recordKey != reading.phoneKey {
            return .init(.broken, "My key isn\u{2019}t your Mac\u{2019}s anymore", owner: .personOnPhone,
                         lever: "Your Mac holds a newer pairing key, or another Mac took the pairing. Tap Pair with Mac to take your Mac\u{2019}s current key.")
        }
        if let failure = reading.failure {
            return .init(.waiting, last + failure, owner: .network,
                         lever: "Refresh the connection when iCloud is available to read your Mac's current key.")
        }
        if let comparison = pairingStore.comparison { return comparison.fact }
        guard pairingStore.isICloudPaired else {
            return .init(.waiting, "Chat uses your Mac’s key.", owner: .personOnPhone, lever: NAPairingConfirmation.purpose + ".")
        }
        if let step = pairingStore.confirmationStep { return .init(.waiting, step) }
        return .init(.holds, pairingStore.checkedPairing && pathObserver.isOffline != true ? "Paired with \(mac)" : "Last known pairing with \(mac)")
    }

    var interruption: MacWait? {
        if bridge.accountFailure != nil || bridge.pairingKeyRead == .account { return .account }
        if pathObserver.isOffline == true { return .offline }
        guard let pairingStore, pairingStore.isPaired, !pairingStore.isRepairingConnection else { return nil }
        if pairingFact.state == .broken { return nil }
        if !bridge.usesCloudKitDeviceTransport { return .unavailable }
        let store = ChatStore.shared
        let pairing = store.currentPairing
        var cloud: MacWait?
        for send in store.outgoing where send.pull == nil && send.pairingFingerprint == pairing {
            switch send.stopped?.cause {
            case .account: return .account
            case .connection: cloud = .cloud
            default: break
            }
        }
        if PhoneHand.shared.cloudFull { return .storage }
        if PhoneHand.shared.standing == .missing { return .missing }
        if let cloud { return cloud }
        switch bridge.macWord {
        case .asleep: return .asleep
        case .closed: return .closed
        case .restarting: return .restarting
        case .here: return macContactIsCurrent || isConnecting ? nil : .silent
        }
    }

    var connection: NAPhoneConnection {
        let wait = interruption
        var transport = NAPhoneConnection.Fact(.holds, "iCloud is carrying our messages")
        var exchange = NAPhoneConnection.Fact(.waiting, "I haven’t heard from your Mac yet")
        if let left = bridge.macWord.line {
            exchange = .init(.waiting, left, owner: .personOnMac)
        } else if let lastSeenAt {
            exchange = .init(macContactIsCurrent ? .holds : .waiting,
                             "I heard from your Mac \(lastSeenAt.formatted(date: .abbreviated, time: .shortened))")
        }
        switch wait {
        case .asleep, .closed, .restarting: exchange.lever = wait?.line
        case .silent: exchange = MacWait.silent.fact
        case .some(let wait): transport = wait.fact
        case nil:
            if isConnecting && !macContactIsCurrent { transport = .init(.waiting, "Finding your Mac…") }
            else if !bridge.usesCloudKitDeviceTransport { transport = .init(.waiting, "Pair with your Mac to connect") }
        }
        if PhoneAlerts.shared.failed.contains(.messages), transport.state == .holds {
            transport = .init(.waiting, "iCloud can’t wake this \(PhoneDevice.name) for your Mac’s messages. I read them whenever the app opens.",
                              owner: .network, lever: "I register for alerts each time the app opens.")
        }
        return NAPhoneConnection(pairing: pairingFact, transport: transport, exchange: exchange)
    }

    var line: String {
        if let interruption { return interruption.line }
        let state = connection
        return state.holds ? "Here" : state.headline.line
    }

    func configureICloud() {
        bridge.setup()
        bridge.startForegroundReceiving()
        refreshConnection()
    }

    func disconnect() {
        bridge.tearDown()
        refreshConnection()
    }

    func repairConnection() async throws {
        guard let pairingStore else { throw SyncError.notSetup }
        guard !pairingStore.isRepairingConnection else {
            throw SyncError.busy("Connection repair is in progress.")
        }
        let sync = iCloudSyncEngine.shared
        pairingStore.isRepairingConnection = true
        defer { pairingStore.isRepairingConnection = false }
        let mailboxes = sync.connectionRepairMailboxes()
        try await iCloudSyncEngine.reconcileActionsForConnectionRepair(
            transactions: mailboxes.transactions, responses: mailboxes.responses
        )
        try pairingStore.clearPairingForConnectionRepair()
        bridge.clearMacConfirmationForConnectionRepair()
        bridge.tearDown()
        sync.clearConnectionDeliveryHistory()
        refreshConnection()
        bridge.setup()
        refreshConnection()
    }

    static func chatSendMetadata(
        controls: ChatRuntimeControls,
        suppressRemoteUserAppend: Bool,
        replacementAssistantMessageID: UUID?,
        inHand: InHand? = nil
    ) throws -> [String: String] {
        var metadata = try controls.metadata(transport: "icloud")
        try inHand?.send(in: &metadata)
        if suppressRemoteUserAppend, let replacementAssistantMessageID {
            metadata["suppressUserAppend"] = "true"
            metadata["replacementAssistantMessageId"] = replacementAssistantMessageID.uuidString
        }
        return metadata
    }

    @discardableResult
    func pollICloudRepliesNow() async -> Bool {
        let delivered = await bridge.pollIncomingNow()
        refreshConnection()
        return delivered
    }

    func refreshConnection() {
        presenceExpiryTask?.cancel()
        presenceExpiryTask = nil
        let now = Date()
        if case .current = StatusConnectionPresentation.syncState(lastSyncedAt: lastSeenAt, now: now, staleAfter: NAMacPresence.phoneWindow) {
            macContactIsCurrent = true
        } else {
            macContactIsCurrent = false
        }
        guard let lastSeenAt else { return }
        let date = lastSeenAt.timeIntervalSince(now) > 60
            ? lastSeenAt.addingTimeInterval(-60) : lastSeenAt.addingTimeInterval(NAMacPresence.phoneWindow)
        let delay = date.timeIntervalSince(now)
        guard delay > 0 else { return }
        presenceExpiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            self?.refreshConnection()
        }
    }
}

enum MacWait: Equatable, Sendable {
    case missing, asleep, closed, restarting, silent, offline, account, storage, cloud, unavailable

    static let updateTitle = "Get the Mac update"
    private static let offlineLine = "I’m offline — reconnect this \(PhoneDevice.name) to Wi-Fi or cellular data."
    private static let unavailableLine = "I can’t use iCloud here — check this \(PhoneDevice.name)’s iCloud settings."
    var update: URL? { self == .missing ? URL(string: ProductLinks.macApp) : nil }

    var line: String {
        switch self {
        case .missing: "I can’t find our chat yet — open NativeAgent 0.6.31 on your Mac while it’s awake and online."
        case .asleep: "Wake your Mac so I can continue."
        case .closed: "Open NativeAgent on your Mac so I can continue."
        case .restarting: "I’ll continue when NativeAgent finishes restarting on your Mac."
        case .silent: "I’m waiting for your Mac — keep it awake and online with NativeAgent open."
        case .offline: Self.offlineLine
        case .account: DeviceSyncAccountFailure.phoneMessage
        case .unavailable: Self.unavailableLine
        case .storage: "I can’t save to iCloud until you free some space."
        case .cloud: "I’ll check delivery when I can reach iCloud again."
        }
    }

    var fact: NAPhoneConnection.Fact {
        switch self {
        case .offline: .init(.broken, line, owner: .network)
        case .account, .storage, .unavailable: .init(.broken, line, owner: .iCloudAccount)
        case .cloud: .init(.waiting, line, owner: .network)
        default: .init(.waiting, line, owner: .personOnMac)
        }
    }
}
