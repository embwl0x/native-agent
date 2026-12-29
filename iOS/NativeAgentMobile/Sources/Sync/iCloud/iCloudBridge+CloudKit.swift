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
            self.startForegroundReceiving(reconnecting: true)
        }
    }

    private func readMacPresence() async {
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
                let cause = pairingStore.secretStorageError ?? "The Mac pairing key could not be installed on this \(PhoneDevice.name)."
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
        deviceIncomingSetupTask = Task { [weak self] in
            defer {
                if self?.setupGeneration == generation { self?.deviceIncomingSetupTask = nil }
            }
            await iCloudSyncEngine.shared.resumeStorage(snapshots: false)
            guard self?.setupGeneration == generation else { return }
            await self?.readMacPairingKey()
            guard self?.setupGeneration == generation else { return }
            transport.observeStatus(
                key: NAProviderCatalogStatusCodec.statusKey,
                pairingSecret: { [weak self] in await self?.pairingSecretForPhoneRequests },
                onApply: { @MainActor [weak self] value, writtenAt, originatingPairing, _ in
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
    }

    @objc private nonisolated func cloudKitAppDidBecomeActive(_ note: Notification) {
        Task { @MainActor in self.startForegroundReceiving() }
    }

    @objc private nonisolated func cloudKitAppWillResignActive(_ note: Notification) {
        Task { @MainActor in
            guard VoiceLine.shared.phase == .closed else { return }
            self.stopForegroundReceiving()
            guard PhoneHand.shared.standing == .here else { return }
            await BackgroundTime.hold("NativeAgent leaving") { try? await PhoneHand.shared.show(isLooking: false) }
        }
    }

    func sendAccepted() {
        readAfterSend = true
        foregroundNap?.cancel()
    }

    func conversationReadBegan() {
        readAfterSend = false
        foregroundNap?.cancel()
    }

    func stopForegroundReceiving() {
        foregroundNap?.cancel()
        foregroundNap = nil
        foregroundReceiveTask?.cancel()
        foregroundReceiveTask = nil
        foregroundReceiveID = nil
        foregroundPresenceTask?.cancel()
        foregroundPresenceTask = nil
        foregroundPresenceID = nil
        foregroundCatchUpTask?.cancel()
        foregroundCatchUpTask = nil
        foregroundPairing = nil
    }

    func startForegroundReceiving(reconnecting: Bool = false) {
        guard deviceTransport != nil else { return }
        let pairing = pairingStore?.iCloudPairingSecret
        guard PhoneHand.isInFront else {
            if pairing != nil { iCloudSyncEngine.shared.cloudKitCatchUpIncomplete = true }
            if reconnecting {
                Task {
                    await registerFailedPush()
                    await ChatStore.shared.sendWhatWasShared()
                }
            }
            return
        }
        let generation = setupGeneration
        if foregroundReceiveTask == nil || foregroundPairing != pairing || reconnecting {
            if foregroundReceiveTask != nil { sendAccepted() }
            beginCatchUp(pairing)
        }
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
                while !Task.isCancelled, let self, self.setupGeneration == generation, PhoneHand.isInFront {
                    let accountGeneration = self.accountFailureGeneration
                    let pairing = self.pairingStore?.iCloudPairingSecret
                    let result = await self.readConversation(toTheEnd: true, fresh: false)
                    guard !Task.isCancelled, self.setupGeneration == generation else { return }
                    guard pairing == self.pairingStore?.iCloudPairingSecret else { continue }
                    self.settle(result, accountGeneration: accountGeneration, source: "foreground")
                    var wait = ChatStore.shared.isAwaitingMac || ActionResponseWaiters.shared.isWaiting ? Self.nearRest : Self.rest
                    if case .failure(let error, _) = result {
                        failures += 1
                        wait = DeviceSyncError.retryAfter(error) ?? min(6, Self.nearRest * Double(1 << min(failures, 4)))
                    } else {
                        failures = 0
                        if case .success = result, self.readAfterSend { continue }
                    }
                    let nap = Task { [wait] in try await Task.sleep(for: .seconds(wait)) }
                    if failures == 0 { self.foregroundNap = nap }
                    _ = await withTaskCancellationHandler { await nap.result } onCancel: { nap.cancel() }
                    if self.foregroundReceiveID == id { self.foregroundNap = nil }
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
                var first = true
                while !Task.isCancelled, let self, self.setupGeneration == generation, PhoneHand.isInFront {
                    async let isMacThere: Void = self.readMacPresence()
                    let asked = await self.sayLooking(generation)
                    await isMacThere
                    guard !Task.isCancelled, self.setupGeneration == generation else { return }
                    PhoneHand.shared.takeLetters()
                    if !first, self.pairingStore?.iCloudPairingSecret != nil, self.foregroundCatchUpTask == nil, !self.isRefreshing {
                        await self.readMacPairingKey()
                        if iCloudSyncEngine.shared.cloudKitCatchUpIncomplete {
                            _ = await self.drainDeviceTransportResult(.owed)
                        }
                    }
                    first = false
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

    func readConversation(toTheEnd: Bool = false, fresh: Bool = true, recovery: DeviceSyncRecovery = .init()) async -> DeviceSyncDrainResult {
        guard pairingStore?.iCloudPairingSecret != nil, pairingStore?.isRepairingConnection != true else { return .skipped(0) }
        do { return .success(try await PhoneHand.shared.read(onePage: !toTheEnd, fresh: fresh, applied: recovery.didApplyData) ? 1 : 0) }
        catch is CancellationError { return .skipped(0) }
        catch let error as DeviceSyncError { return .failure(error) }
        catch { return .failure(.underlying(message: error.localizedDescription)) }
    }

    private func settle(_ result: DeviceSyncDrainResult, accountGeneration: UInt64, source: String) {
        if case .failure(.account(let failure), _) = result { recordAccountFailure(failure) }
        if case .success = result {
            if accountGeneration == accountFailureGeneration { clearAccountFailure(source: source) }
            onTransportSucceeded?()
        }
    }

    private func beginCatchUp(_ pairing: Data?) {
        guard let transport = deviceTransport else { return }
        if foregroundCatchUpTask != nil {
            guard foregroundPairing != pairing else { return }
            foregroundCatchUpTask?.cancel()
        }
        foregroundPairing = pairing
        let generation = setupGeneration
        foregroundCatchUpTask = Task {
            defer { if !Task.isCancelled { foregroundCatchUpTask = nil } }
            _ = await drainDeviceTransportResult(.opening)
            guard generation == setupGeneration, !Task.isCancelled else { return }
            let secret = pairingStore?.iCloudPairingSecret
            foregroundPairing = secret
            let registered = await transport.registerPush(DevicePushRegistration.allCases, pairing: secret)
            guard generation == setupGeneration, !Task.isCancelled, pairingStore?.iCloudPairingSecret == secret else { return }
            PhoneAlerts.shared.note(registered)
            await PhoneAlerts.shared.readPermission()
        }
    }

    func registerFailedPush() async {
        let failed = PhoneAlerts.shared.failed
        guard foregroundCatchUpTask == nil, !failed.isEmpty, let transport = deviceTransport else { return }
        let generation = setupGeneration, secret = pairingStore?.iCloudPairingSecret
        let registered = await transport.registerPush(failed, pairing: secret)
        guard generation == setupGeneration, pairingStore?.iCloudPairingSecret == secret else { return }
        PhoneAlerts.shared.note(registered)
    }

    @discardableResult
    func readReplies(recovery: DeviceSyncRecovery = .init()) async -> DeviceSyncDrainResult {
        let generation = setupGeneration, pairing = pairingStore?.iCloudPairingSecret
        let accountGeneration = accountFailureGeneration
        let read = await readConversation(recovery: recovery)
        guard generation == setupGeneration, pairing == pairingStore?.iCloudPairingSecret, recovery.isActive else { return .skipped(0) }
        settle(read, accountGeneration: accountGeneration, source: "replies")
        PhoneHand.shared.takeLetters()
        return read
    }

    func pagesChanged(_ secret: Data) {
        guard secret == pairingStore?.iCloudPairingSecret else { return }
        guard PhoneHand.isInFront else {
            iCloudSyncEngine.shared.cloudKitCatchUpIncomplete = true
            return
        }
        pendingPages = secret
        if !isRefreshing { Task { await drainDeviceTransportResult(.hint) } }
    }

    typealias Refresh = (result: DeviceSyncDrainResult, checked: Set<String>)
    enum RefreshReason: String { case explicit, opening, owed, hint }

    func drainDeviceTransportResult(_ reason: RefreshReason = .explicit, recovery: DeviceSyncRecovery = .init()) async -> Refresh {
        guard let ck = deviceTransport else { return (.skipped(0), []) }
        let generation = setupGeneration
        let sync = iCloudSyncEngine.shared
        if reason == .opening, pairingStore?.isPaired == true { sync.cloudKitCatchUpIncomplete = true }
        while isRefreshing, reason == .explicit || reason == .opening, generation == setupGeneration, recovery.isActive {
            for await busy in Observations({ [self] in isRefreshing }) where !busy { break }
        }
        guard !isRefreshing, generation == setupGeneration, recovery.isActive,
              pairingStore?.isRepairingConnection != true else { return (.skipped(0), []) }
        if reason == .hint {
            guard let pendingPages, pendingPages == pairingStore?.iCloudPairingSecret, PhoneHand.isInFront else { return (.skipped(0), []) }
        }
        if reason == .owed {
            guard sync.cloudKitCatchUpIncomplete, pairingStore?.isPaired == true else { return (.skipped(0), []) }
        }
        isRefreshing = true
        defer {
            if generation == setupGeneration {
                isRefreshing = false
                if let pendingPages, recovery.isActive { pagesChanged(pendingPages) }
            }
        }
        let accountGeneration = accountFailureGeneration
        let setup = deviceIncomingSetupTask
        if reason == .opening, pairingStore?.usesICloudTransport == true {
            let cached = sync.snapshotDir != nil
            await sync.resumeStorage()
            if cached, recovery.isActive { await sync.refreshLightweightSnapshots() }
            guard generation == setupGeneration, recovery.isActive else { return (.skipped(0), []) }
            if let group = sync.foregroundSnapshotGroup, group != .core { await sync.refreshSnapshotGroup(group) }
        } else if reason == .explicit, sync.snapshotDir == nil {
            await sync.resumeStorage()
        }
        await setup?.value
        guard generation == setupGeneration, recovery.isActive else { return (.skipped(0), []) }
        if reason == .opening, pairingStore?.usesICloudTransport == true {
            await ChatStore.shared.sendWhatWasShared()
        }
        guard generation == setupGeneration, recovery.isActive else { return (.skipped(0), []) }
        var pairingFailure: DeviceSyncError?
        let needsKey = reason == .opening || (reason == .hint && macPairingKey?.isCurrent(pairingStore?.iCloudPairingSecret) != true)
        if reason == .explicit || (needsKey && setup == nil) {
            if case .failure(let error) = await readMacPairingKey(recovery: recovery) {
                pairingFailure = .underlying(message: error.localizedDescription)
            }
        }
        guard generation == setupGeneration, recovery.isActive else { return (.skipped(0), []) }
        let pairing = pairingStore?.iCloudPairingSecret
        let read: DeviceSyncDrainResult = reason == .explicit ? await readReplies(recovery: recovery) : .success(0)
        guard generation == setupGeneration, pairing == pairingStore?.iCloudPairingSecret, recovery.isActive else { return (read, []) }
        if reason == .hint {
            guard pendingPages == pairing, PhoneHand.isInFront else { return (.skipped(0), []) }
        }
        guard macPairingKey?.isCurrent(pairing) == true, pairingStore?.isRepairingConnection != true else {
            pendingPages = nil
            if pairingStore?.isPaired == true { sync.cloudKitCatchUpIncomplete = true }
            if let pairingFailure { return (.failure(pairingFailure, dispatched: read.dispatchedCount), []) }
            if case .failure = read { return (read, []) }
            return (.skipped(read.dispatchedCount), [])
        }
        let pages = await refreshPages(ck, generation: generation, pairing: pairing, accountGeneration: accountGeneration,
                                       recovery: recovery, source: reason.rawValue)
        let count = read.dispatchedCount + pages.result.dispatchedCount
        if let pairingFailure { return (.failure(pairingFailure, dispatched: count), []) }
        if case .failure(let error, _) = read { return (.failure(error, dispatched: count), pages.checked) }
        if case .failure(let error, _) = pages.result { return (.failure(error, dispatched: count), pages.checked) }
        if case .success = read, case .success = pages.result { return (.success(count), pages.checked) }
        return (.skipped(count), pages.checked)
    }

    private func refreshPages(_ transport: CloudKitDeviceTransport, generation: Int, pairing: Data?, accountGeneration: UInt64,
                              recovery: DeviceSyncRecovery, source: String) async -> Refresh {
        pendingPages = nil
        let pages = await transport.drainStatusResult(pairing: pairing, recovery: recovery)
        guard generation == setupGeneration, pairing == pairingStore?.iCloudPairingSecret, recovery.isActive else { return (.skipped(0), []) }
        guard pairingStore?.isPaired == true else { return pages }
        let sync = iCloudSyncEngine.shared
        guard case .success = pages.result else {
            sync.cloudKitCatchUpIncomplete = true
            if case .failure(let failure, _) = pages.result { sync.cloudKitCatchUpFailure = failure }
            return pages
        }
        guard sync.cloudKitCatchUpIncomplete else { return pages }
        let refreshed = await sync.refreshLightweightSnapshots()
        guard generation == setupGeneration, pairing == pairingStore?.iCloudPairingSecret, recovery.isActive else { return (.skipped(0), []) }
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
            return await readReplies(recovery: recovery).dispatchedCount > 0
        }
        guard CloudKitDeviceTransport.isDeviceSyncNotification(userInfo)
                || (userInfo["nativeAgentWake"] as? String) == "notification" else { return false }
        return await pollIncomingNow(recovery: recovery)
    }
}
