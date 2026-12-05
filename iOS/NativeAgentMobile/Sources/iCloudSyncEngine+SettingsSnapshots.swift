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
        async let latestTrust = readTrustSnapshot(in: snapshotDir)
        async let latestPersonality: SnapshotReading<PersonalityProfile> = Self.loadSnapshotObjectOnly(named: "personality.json", in: snapshotDir)
        async let latestConnectors: SnapshotReading<[MobileConnectorSnapshot]> = Self.loadSnapshotArrayOnly(named: "connectors.json", in: snapshotDir)
        async let latestHealth: SnapshotReading<RuntimeHealth> = Self.loadSnapshotObjectOnly(named: "health.json", in: snapshotDir)
        let (trustRead, personalityRead, connectorRead, healthRead, hasFaces) =
            await (latestTrust, latestPersonality, latestConnectors, latestHealth, facesLoaded)
        guard lifecycle == lifecycleGeneration,
              personalityPairing == pairingStore?.iCloudPairingSecret, !Task.isCancelled else {
            return SettingsSnapshotRefreshOutcome(availableFields: [], wasSuperseded: true)
        }
        let trustRow = trustRead.value
        let personalityRow = acceptSnapshot(personalityRead, named: "personality.json")
        let connectorRows = acceptSnapshot(connectorRead, named: "connectors.json")
        let healthRow = acceptSnapshot(healthRead, named: "health.json")
        let settingsFaceDamage = faces["settings"]?.error.flatMap { $0.code == "bad_face" ? $0.message : nil }
        var availableFields: Set<SettingsSnapshotRefreshOutcome.Field> = []
        if trustRow != nil { availableFields.insert(.trustPolicy) }
        if personalityRow != nil { availableFields.insert(.personality) }
        if connectorRows != nil { availableFields.insert(.connectors) }
        if healthRow != nil { availableFields.insert(.health) }
        if hasFaces && settingsFaceDamage == nil { availableFields.insert(.faces) }
        let damage = [snapshotHealth.damageSentence(for: SettingsSnapshotRefreshOutcome.filenames), settingsFaceDamage]
            .compactMap { $0 }.joined(separator: " ")
        let outcome = SettingsSnapshotRefreshOutcome(availableFields: availableFields, damage: damage.isEmpty ? nil : damage)
        if let personalityRow { applyPersonality(personalityRow, pairing: personalityPairing) }
        if let connectorRows { applyConnectorSnapshot(connectorRows) }
        if let healthRow { health = healthRow }
        if outcome.state == .refreshed {
            noteRefreshSucceeded(files: SettingsSnapshotRefreshOutcome.filenames)
        } else {
            syncError = outcome.feedbackMessage
        }
        return outcome
    }

    @discardableResult
    func refreshTrustSnapshot() async -> Bool {
        guard let snapshotDir else { return false }
        let read = await readTrustSnapshot(in: snapshotDir)
        return read.value != nil
    }

    /// All Trust readers share this admission/publication boundary; committed receipts publish through its write.
    func readTrustSnapshot(in directory: URL) async -> SnapshotReading<TrustPolicy> {
        let lifecycle = lifecycleGeneration
        return await trustRead.read({ () async -> SnapshotReading<TrustPolicy> in
            await Self.loadSnapshotObjectOnly(named: "trust_policy.json", in: directory)
        }, publish: { read in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            if let policy = acceptSnapshot(read, named: "trust_policy.json") {
                trustPolicy = policy
                noteRefreshSucceeded(files: ["trust_policy.json"])
            } else {
                syncError = snapshotHealth.damageSentence(for: ["trust_policy.json"])
                    ?? "Trust snapshot has not arrived. Keep the Mac app open and check Connection in Settings."
            }
        })
    }
}
