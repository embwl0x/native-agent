import Foundation
import NativeAgentShared
// Blueprint: | `iCloudSyncEngine+SettingsSnapshots.swift` | Settings and Trust snapshot refresh |

extension iCloudSyncEngine {
    @discardableResult
    func refreshSettingsSnapshot() async -> SettingsSnapshotRefreshOutcome {
        guard let snapshotDir else {
            return SettingsSnapshotRefreshOutcome(availableFields: [])
        }
        let lifecycle = lifecycleGeneration
        let personalityPairing = pairingStore?.iCloudPairingSecret
        async let facesLoaded = refreshSnapshotGroup(.faces)
        async let coreReads: Void = readCoreSettings(in: snapshotDir, lifecycle: lifecycle)
        _ = await (coreReads, facesLoaded)
        guard lifecycle == lifecycleGeneration,
              personalityPairing == pairingStore?.iCloudPairingSecret, !Task.isCancelled else {
            return SettingsSnapshotRefreshOutcome(availableFields: [], wasSuperseded: true)
        }
        let settingsFaceDamage = faces["settings"]?.error.flatMap { $0.code == "bad_face" ? $0.message : nil }
        var availableFields = availableSettingsFields
        if settingsFaceDamage != nil { availableFields.remove(.faces) }
        let damage = [snapshotHealth.damageSentence(for: SettingsSnapshotRefreshOutcome.filenames), settingsFaceDamage]
            .compactMap { $0 }.joined(separator: " ")
        let outcome = SettingsSnapshotRefreshOutcome(availableFields: availableFields, damage: damage.isEmpty ? nil : damage)
        if outcome.state == .refreshed {
            noteRefreshSucceeded(files: SettingsSnapshotRefreshOutcome.filenames)
        } else {
            syncError = outcome.feedbackMessage
        }
        return outcome
    }

    func readCoreSettings(in directory: URL, lifecycle: UInt64) async {
        guard lifecycle == lifecycleGeneration else { return }
        let pairing = pairingStore?.iCloudPairingSecret
        async let trust = readTrustSnapshot(in: directory, lifecycle: lifecycle)
        async let profile: Void = readSettingsField(.personality, in: directory, lifecycle: lifecycle,
            owner: { self.personalityRead }, load: Self.loadSnapshotObjectOnly) { (profile: PersonalityProfile) in
            self.applyPersonality(profile, pairing: pairing)
        }
        async let connectors: Void = readSettingsField(.connectors, in: directory, lifecycle: lifecycle,
            owner: { self.connectorsRead }, load: Self.loadSnapshotArrayOnly) { (rows: [MobileConnectorSnapshot]) in
            self.applyConnectorSnapshot(rows)
        }
        async let status: Void = readSettingsField(.health, in: directory, lifecycle: lifecycle,
            owner: { self.healthRead }, load: Self.loadSnapshotObjectOnly) { (value: RuntimeHealth) in self.health = value }
        _ = await (trust, profile, connectors, status)
    }

    private func readSettingsField<Value: Sendable>(
        _ field: SettingsSnapshotRefreshOutcome.Field, in directory: URL, lifecycle: UInt64, owner: @MainActor () -> LatestRead,
        load: @Sendable (String, URL) async -> SnapshotReading<Value>, publish: @MainActor (Value) -> Void
    ) async {
        guard lifecycle == lifecycleGeneration else { return }
        _ = await owner().read({ await load(field.rawValue, directory) }, publish: { read in
            guard lifecycle == lifecycleGeneration else { return }
            if let value = acceptSettingsField(read, field) { publish(value) }
        })
    }

    func acceptSettingsField<Value>(_ read: SnapshotReading<Value>, _ field: SettingsSnapshotRefreshOutcome.Field) -> Value? {
        if read.value != nil { availableSettingsFields.insert(field) }
        else { availableSettingsFields.remove(field) }
        return acceptSnapshot(read, named: field.rawValue)
    }

    @discardableResult
    func refreshTrustSnapshot() async -> Bool {
        guard let snapshotDir else { return false }
        let read = await readTrustSnapshot(in: snapshotDir, lifecycle: lifecycleGeneration)
        return read.value != nil
    }

    func readTrustSnapshot(in directory: URL, lifecycle: UInt64) async -> SnapshotReading<TrustPolicy> {
        guard lifecycle == lifecycleGeneration else { return (nil, nil) }
        let filename = SettingsSnapshotRefreshOutcome.Field.trustPolicy.rawValue
        return await trustRead.read({ () async -> SnapshotReading<TrustPolicy> in
            await Self.loadSnapshotObjectOnly(named: filename, in: directory)
        }, publish: { read in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            if let policy = acceptSettingsField(read, .trustPolicy) {
                trustPolicy = policy
                noteRefreshSucceeded(files: [filename])
            } else {
                syncError = snapshotHealth.damageSentence(for: [filename])
                    ?? "Trust snapshot has not arrived. Keep the Mac app open and check Connection in Settings."
            }
        })
    }
}
