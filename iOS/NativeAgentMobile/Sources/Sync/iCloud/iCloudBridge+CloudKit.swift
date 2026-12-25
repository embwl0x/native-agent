import Foundation
import UIKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `iCloudBridge+CloudKit.swift` | Reading while the phone is open: it says first that someone is looking, reads what came after its place in the conversation, and the Mac's key, presence and pages beside that, resting as long as iCloud asks |

extension iCloudBridge {
    private static let nearRest: TimeInterval = 0.75
    private static let rest: TimeInterval = 3

    @objc nonisolated func cloudKitAccountDidChange(_ note: Notification) {
        Task { @MainActor in
            self.setup()
            self.startForegroundReceiving()
            await self.catchUpCloudKit()
        }
    }

    func readMacPresence() async {
        guard pairingStore?.isRepairingConnection != true,
              let secret = pairingStore?.iCloudPairingSecret else { return }
        let generation = setupGeneration
        guard let transport = deviceTransport else { return }
        do {
            let ticket = presenceRead.begin()
            defer { presenceRead.retire(ticket) }
            let seen = try await transport.peerPresence(pairingSecret: secret)
            guard setupGeneration == generation, pairingStore?.iCloudPairingSecret == secret,
                  pairingStore?.isRepairingConnection != true else { return }
            presenceRead.publish(ticket) { recordMacPresence(seen) }
        } catch {
            guard setupGeneration == generation else { return }
            NSLog("[iCloudBridge] Mac presence could not be read: %ld", (error as NSError).code)
        }
        guard setupGeneration == generation else { return }
        await readMacPairingKey()
    }

    @discardableResult
    func readMacPairingKey(recovery: DeviceSyncRecovery = .init()) async -> Result<Bool, any Error> {
        guard let pairingStore, let transport = deviceTransport else { return .failure(SyncError.notSetup) }
        guard !pairingStore.isRepairingConnection else { return .failure(SyncError.busy("Connection repair is in progress.")) }
        let generation = setupGeneration, accountGeneration = accountFailureGeneration
        let ticket = pairingReads.begin()
        defer { pairingReads.retire(ticket) }
        do {
            let published = try await transport.peekPairing(recovery: recovery)
            guard setupGeneration == generation, self.pairingStore === pairingStore, recovery.isActive else {
                return .failure(CancellationError())
            }
            guard pairingReads.canPublish(ticket) else {
                return macPairingKey?.isCurrent(pairingStore.iCloudPairingSecret) == true ? .success(false) : .failure(CancellationError())
            }
            guard !pairingStore.isRepairingConnection else { return .failure(SyncError.busy("Connection repair is in progress.")) }
            var installed = false
            pairingReads.publish(ticket) { installed = takeMacPairingKey(published.secret) }
            if installed { recovery.didApplyData?() }
            guard pairingStore.iCloudPairingSecret == published.secret else {
                let cause = pairingStore.secretStorageError ?? "The Mac pairing key could not be installed on this iPhone."
                pairingKeyRead = pairingStore.secretStorageError == nil ? .service : .phoneStorage
                return .failure(SyncError.persistence(cause))
            }
            pairingKeyRead = .here
            if accountGeneration == accountFailureGeneration {
                clearAccountFailure(source: "pairing key")
                ChatStore.shared.outgoingCauseEnded(.account)
            }
            return .success(installed)
        } catch {
            guard setupGeneration == generation, self.pairingStore === pairingStore, pairingReads.canPublish(ticket) else {
                return .failure(CancellationError())
            }
            pairingReads.publish(ticket) {}
            let cause = "The Mac pairing key could not be read: \(error.localizedDescription)"
            pairingKeyRead = PairingKeyRead(error)
            if let held = pairingStore.iCloudPairingSecret {
                let previous = macPairingKey.flatMap { $0.phoneKey == held ? $0 : nil }
                macPairingKey = .init(recordKey: previous?.recordKey, phoneKey: held, failure: cause)
            }
            return .failure(SyncError.unsupported(cause))
        }
    }

    private func takeMacPairingKey(_ secret: Data) -> Bool {
        guard secret.count == 32 else {
            NSLog("[iCloudBridge] Rejected malformed CloudKit pairing material (%d bytes)", secret.count)
            return false
        }
        guard let pairingStore else {
            NSLog("[iCloudBridge] Holding CloudKit pairing material until PairingStore is attached")
            return false
        }
        let installed = pairingStore.applyCloudKitPairingSecret(secret)
        if let held = pairingStore.iCloudPairingSecret {
            macPairingKey = MacPairingKeyReading(recordKey: secret, phoneKey: held, failure: nil)
        }
        return installed
    }

    func configureDeviceTransportIfAvailable() throws {
        let transport = try DeviceSyncTransportResolver.makeCloudKitTransport(
            role: .ios,
            containerIdentifier: NativeAgentICloudBridgeConstants.containerID
        )
        deviceTransport = transport
        let generation = setupGeneration
        transport.observeAccountFailures { [weak self] failure in
            guard await self?.setupGeneration == generation else { return }
            await self?.recordAccountFailure(failure)
        }
        NSLog("[iCloudBridge] device transport: CloudKit ACTIVE (role=ios)")

        UIApplication.shared.registerForRemoteNotifications()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(cloudKitAppDidBecomeActive(_:)),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(self,
            selector: #selector(cloudKitAppWillResignActive(_:)),
            name: UIApplication.willResignActiveNotification, object: nil)

        Task {
            do { try await transport.subscribeToPairingChanges() }
            catch { NSLog("[iCloudBridge] Pairing subscription failed: %ld", (error as NSError).code) }
        }
        deviceIncomingSetupTask = Task {
            defer {
                if setupGeneration == generation { deviceIncomingSetupTask = nil }
            }
            await iCloudSyncEngine.shared.enableCloudKitSnapshotCache()
            guard setupGeneration == generation else { return }
            await readMacPairingKey()
            guard setupGeneration == generation else { return }
            transport.observeStatus(
                key: NAProviderCatalogStatusCodec.statusKey,
                pairingSecret: { [weak self] in await self?.pairingSecretForPhoneRequests },
                onApply: { @MainActor [weak self = self] value, writtenAt, originatingPairing, _ in
                    guard self?.setupGeneration == generation else { return false }
                    let applied = await iCloudSyncEngine.shared.applyProviderCatalogStatus(value, originatingPairing: originatingPairing) {
                        self?.setupGeneration == generation
                    }
                    if applied, let writtenAt {
                        self?.recordMacConfirmation(at: writtenAt)
                    }
                    return applied
                }
            )
            for group in NAMobileSnapshotGroup.allCases {
                transport.observeStatus(
                    key: group.statusKey,
                    pairingSecret: { [weak self] in await self?.pairingSecretForPhoneRequests },
                    onApply: { [weak self] value, writtenAt, originatingPairing, recovery in
                        guard await self?.setupGeneration == generation else { return false }
                        return await iCloudSyncEngine.shared.applyCloudKitSnapshotStatus(
                            value,
                            group: group,
                            originatingPairing: originatingPairing,
                            writtenAt: writtenAt,
                            recovery: recovery
                        )
                    }
                )
            }
        }
        startForegroundReceiving()
        Task {
            guard setupGeneration == generation else { return }
            await self.catchUpCloudKit()
        }
    }

    @objc private nonisolated func cloudKitAppDidBecomeActive(_ note: Notification) {
        Task { @MainActor in
            self.startForegroundReceiving()
            await self.catchUpCloudKit()
        }
    }

    @objc private nonisolated func cloudKitAppWillResignActive(_ note: Notification) {
        Task { @MainActor in
            guard VoiceLine.shared.phase == .closed else { return }
            self.stopForegroundReceiving()
            guard PhoneHand.shared.standing == .here else { return }
            await BackgroundTime.hold("NativeAgent leaving") { try? await PhoneHand.shared.show(isLooking: false) }
        }
    }

    func stopForegroundReceiving() {
        foregroundReceiveTask?.cancel()
        foregroundReceiveTask = nil
        foregroundReceiveID = nil
        foregroundPresenceTask?.cancel()
        foregroundPresenceTask = nil
        foregroundPresenceID = nil
        foregroundCatchUpTask?.cancel()
    }

    func startForegroundReceiving() {
        guard UIApplication.shared.applicationState == .active || VoiceLine.shared.phase != .closed,
              deviceTransport != nil else { return }
        let generation = setupGeneration
        if foregroundReceiveTask == nil {
            let id = UUID()
            foregroundReceiveID = id
            foregroundReceiveTask = Task { [weak self] in
                defer {
                    if self?.foregroundReceiveID == id {
                        self?.foregroundReceiveTask = nil
                        self?.foregroundReceiveID = nil
                    }
                }
                var failures = 0
                while !Task.isCancelled, let self, self.setupGeneration == generation,
                      UIApplication.shared.applicationState == .active || VoiceLine.shared.phase != .closed {
                    let accountGeneration = self.accountFailureGeneration
                    let pairing = self.pairingStore?.iCloudPairingSecret
                    let result = await self.readConversation()
                    guard !Task.isCancelled, self.setupGeneration == generation else { return }
                    guard pairing == self.pairingStore?.iCloudPairingSecret else { continue }
                    self.settle(result, accountGeneration: accountGeneration, source: "foreground")
                    var wait = ChatStore.shared.isAwaitingMac || ActionResponseWaiters.shared.isWaiting ? Self.nearRest : Self.rest
                    if case .failure(let error, _) = result {
                        failures += 1
                        wait = DeviceSyncError.retryAfter(error) ?? min(6, Self.nearRest * Double(1 << min(failures, 4)))
                    } else { failures = 0 }
                    do { try await Task.sleep(for: .seconds(wait)) }
                    catch { return }
                }
            }
        }
        if foregroundPresenceTask == nil {
            let id = UUID()
            foregroundPresenceID = id
            foregroundPresenceTask = Task { [weak self] in
                defer {
                    if self?.foregroundPresenceID == id {
                        self?.foregroundPresenceTask = nil
                        self?.foregroundPresenceID = nil
                    }
                }
                while !Task.isCancelled, let self, self.setupGeneration == generation,
                      UIApplication.shared.applicationState == .active || VoiceLine.shared.phase != .closed {
                    async let isMacThere: Void = self.readMacPresence()
                    let asked = await self.sayLooking(generation)
                    await isMacThere
                    guard !Task.isCancelled, self.setupGeneration == generation else { return }
                    PhoneHand.shared.takeLetters()
                    self.continueForegroundCatchUp()
                    do { try await Task.sleep(for: .seconds(max(NAPhoneForegroundPresence.beat, asked ?? 0))) }
                    catch { return }
                }
            }
        }
    }

    private func sayLooking(_ generation: Int) async -> TimeInterval? {
        guard pairingStore?.iCloudPairingSecret != nil, pairingStore?.isRepairingConnection != true else { return nil }
        do {
            try await PhoneHand.shared.show(isLooking: true)
            return nil
        } catch {
            if setupGeneration == generation { NSLog("[iCloudBridge] phone presence was not accepted: %ld", (error as NSError).code) }
            return DeviceSyncError.retryAfter(error)
        }
    }

    func readConversation(toTheEnd: Bool = false) async -> DeviceSyncDrainResult {
        guard pairingStore?.iCloudPairingSecret != nil, pairingStore?.isRepairingConnection != true else { return .skipped(0) }
        if !toTheEnd, let failure = longReadFailure {
            longReadFailure = nil
            return failure
        }
        guard longRead != nil || !PhoneHand.shared.isWhole else { return await readZone() }
        let reading = longRead ?? readBeside()
        longRead = reading
        return toTheEnd ? await reading.value : .skipped(0)
    }

    private func readBeside() -> Task<DeviceSyncDrainResult, Never> {
        let generation = setupGeneration, accountGeneration = accountFailureGeneration
        return Task {
            let result = await BackgroundTime.hold("NativeAgent conversation") { await readZone() }
            guard generation == setupGeneration else { return .skipped(0) }
            longRead = nil
            if case .failure = result { longReadFailure = result } else { longReadFailure = nil }
            settle(result, accountGeneration: accountGeneration, source: "conversation")
            return result
        }
    }

    private func settle(_ result: DeviceSyncDrainResult, accountGeneration: UInt64, source: String) {
        if case .failure(.account(let failure), _) = result { recordAccountFailure(failure) }
        if case .success = result {
            if accountGeneration == accountFailureGeneration { clearAccountFailure(source: source) }
            onTransportSucceeded?()
        }
    }

    private func readZone() async -> DeviceSyncDrainResult {
        do { return .success(try await PhoneHand.shared.read() ? 1 : 0) }
        catch is CancellationError { return .skipped(0) }
        catch let error as DeviceSyncError { return .failure(error) }
        catch { return .failure(.underlying(message: error.localizedDescription)) }
    }

    private func continueForegroundCatchUp() {
        guard iCloudSyncEngine.shared.cloudKitCatchUpIncomplete,
              !isRefreshing, foregroundCatchUpTask == nil else { return }
        foregroundCatchUpTask = Task {
            defer { foregroundCatchUpTask = nil }
            _ = await drainDeviceTransportResult(onlyIfCatchUpOwed: true)
        }
    }

    func catchUpCloudKit() async {
        guard pairingStore?.isRepairingConnection != true, let transport = deviceTransport else { return }
        let generation = setupGeneration
        await deviceIncomingSetupTask?.value
        guard generation == setupGeneration, !Task.isCancelled else { return }
        _ = await drainDeviceTransportResult(refreshCachedSnapshots: true)
        guard generation == setupGeneration, !Task.isCancelled else { return }
        let registered = await transport.registerPush(DevicePushRegistration.allCases, pairing: pairingStore?.iCloudPairingSecret)
        guard generation == setupGeneration, !Task.isCancelled else { return }
        PhoneAlerts.shared.note(registered)
        await PhoneAlerts.shared.readPermission()
    }

    func registerFailedPush() async {
        let failed = PhoneAlerts.shared.failed
        guard !failed.isEmpty, let transport = deviceTransport else { return }
        let generation = setupGeneration
        let registered = await transport.registerPush(failed, pairing: pairingStore?.iCloudPairingSecret)
        guard generation == setupGeneration else { return }
        PhoneAlerts.shared.note(registered)
    }

    @discardableResult
    func drainDeviceTransport(recovery: DeviceSyncRecovery = .init()) async -> Bool {
        (await drainDeviceTransportResult(recovery: recovery)).dispatchedCount > 0
    }

    func refreshFromNow() async {
        while isRefreshing, !Task.isCancelled {
            for await isBusy in Observations({ [self] in isRefreshing }) where !isBusy { break }
        }
        await drainDeviceTransport()
    }

    func drainDeviceTransportResult(
        refreshCachedSnapshots: Bool = false,
        onlyIfCatchUpOwed: Bool = false,
        recovery: DeviceSyncRecovery = .init()
    ) async -> DeviceSyncDrainResult {
        guard recovery.isActive, let ck = deviceTransport else { return .skipped(0) }
        let generation = setupGeneration
        if let setup = deviceIncomingSetupTask { await setup.value }
        guard generation == setupGeneration, recovery.isActive else { return .skipped(0) }
        let sync = iCloudSyncEngine.shared
        if onlyIfCatchUpOwed {
            guard sync.cloudKitCatchUpIncomplete, pairingStore?.isPaired == true,
                  pairingStore?.isRepairingConnection != true else { return .skipped(0) }
        }
        if refreshCachedSnapshots, pairingStore?.isPaired == true {
            sync.cloudKitCatchUpIncomplete = true
        }
        if isRefreshing {
            if !onlyIfCatchUpOwed { isRefreshOwed = true }
            return .skipped(0)
        }
        isRefreshing = true
        defer {
            if generation == setupGeneration {
                isRefreshing = false
                if isRefreshOwed {
                    isRefreshOwed = false
                    if recovery.isActive {
                        Task { await self.drainDeviceTransport(recovery: recovery) }
                    }
                }
            }
        }
        return await receiveAndRefresh()

        @MainActor func receiveAndRefresh() async -> DeviceSyncDrainResult {
            let accountGeneration = accountFailureGeneration
            var pairingFailure: DeviceSyncError?
            if case .failure(let error) = await readMacPairingKey(recovery: recovery) {
                pairingFailure = .underlying(message: error.localizedDescription)
            }
            guard generation == setupGeneration, recovery.isActive else { return .skipped(0) }
            let pairing = pairingStore?.iCloudPairingSecret
            let read = await readConversation()
            guard generation == setupGeneration, pairing == pairingStore?.iCloudPairingSecret else { return .skipped(0) }
            PhoneHand.shared.takeLetters()
            settle(read, accountGeneration: accountGeneration, source: onlyIfCatchUpOwed ? "presence" : "refresh")
            if read.dispatchedCount > 0 { recovery.didApplyData?() }
            guard recovery.isActive else { return read }
            let pages = await refreshPages(ck, generation: generation, pairing: pairing, accountGeneration: accountGeneration, recovery: recovery,
                                           source: onlyIfCatchUpOwed ? "presence" : "refresh")
            let count = read.dispatchedCount + pages.dispatchedCount
            if let pairingFailure { return .failure(pairingFailure, dispatched: count) }
            if case .failure(let error, _) = read { return .failure(error, dispatched: count) }
            if case .failure(let error, _) = pages { return .failure(error, dispatched: count) }
            return .success(count)
        }
    }

    private func refreshPages(_ transport: CloudKitDeviceTransport, generation: Int, pairing: Data?, accountGeneration: UInt64,
                              recovery: DeviceSyncRecovery, source: String) async -> DeviceSyncDrainResult {
        let pages = await transport.drainStatusResult(recovery: recovery)
        guard generation == setupGeneration, pairing == pairingStore?.iCloudPairingSecret, recovery.isActive else { return .skipped(0) }
        guard pairingStore?.isPaired == true else { return pages }
        let sync = iCloudSyncEngine.shared
        guard case .success = pages else {
            sync.cloudKitCatchUpIncomplete = true
            if case .failure(let failure, _) = pages { sync.cloudKitCatchUpFailure = failure }
            return pages
        }
        guard sync.cloudKitCatchUpIncomplete else { return pages }
        let refreshed = await sync.refreshLightweightSnapshots()
        guard generation == setupGeneration, pairing == pairingStore?.iCloudPairingSecret, recovery.isActive else { return .skipped(0) }
        if refreshed, accountGeneration == accountFailureGeneration {
            sync.cloudKitCatchUpIncomplete = false
            sync.cloudKitCatchUpFailure = nil
            NSLog("[phone-pipe] snapshot catch-up completed source=%@", source)
        }
        return pages
    }

    private func clearAccountFailure(source: String) {
        guard accountFailure != nil else { return }
        accountFailure = nil
        onAccountRecovered?()
        NSLog("[phone-pipe] account recovered source=%@", source)
    }

    @discardableResult
    func drainIfDeviceSyncPush(_ userInfo: [AnyHashable: Any], recovery: DeviceSyncRecovery = .init()) async -> Bool {
        guard deviceTransport != nil else { return false }
        if CloudKitDeviceTransport.isConversationNotification(userInfo) {
            let accountGeneration = accountFailureGeneration
            let read = await readConversation(toTheEnd: true)
            PhoneHand.shared.takeLetters()
            settle(read, accountGeneration: accountGeneration, source: "push")
            return read.dispatchedCount > 0
        }
        guard CloudKitDeviceTransport.isDeviceSyncNotification(userInfo)
                || (userInfo["nativeAgentWake"] as? String) == "notification" else { return false }
        return await drainDeviceTransport(recovery: recovery)
    }
}
