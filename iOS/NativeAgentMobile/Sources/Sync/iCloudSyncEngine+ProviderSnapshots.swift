import Foundation
import NativeAgentShared
// Blueprint: | `iCloudSyncEngine+ProviderSnapshots.swift` | Provider catalog, model group and controls refresh |

extension iCloudSyncEngine {
    @discardableResult
    func applyProviderCatalogStatus(_ value: String, originatingPairing pairing: Data, isCurrent: @MainActor () -> Bool) async -> Bool {
        let lifecycle = lifecycleGeneration
        guard pairing.count == 32, pairing == pairingStore?.iCloudPairingSecret else { return false }
        let result = await Task.detached(priority: .userInitiated) { () throws -> ([ProviderInfo], MacSnapshotRead<[String: NAProviderSurfaceSelection]>) in
            let catalog = try NAProviderCatalogStatusCodec.decode(value)
            let providers = catalog.providers.map { provider in
                ProviderInfo(
                    provider_id: provider.providerID,
                    display_name: provider.displayName,
                    auth_modes: provider.authModes,
                    auth_status: ProviderAuthStatus(
                        provider_id: provider.providerID,
                        state: provider.authState,
                        detail: "",
                        user_info: nil,
                        last_checked_at: nil,
                        eligible: provider.eligible
                    ),
                    models: provider.models.map { model in
                        ProviderModelInfo(
                            id: model.id,
                            name: model.name,
                            context_length: model.contextLength,
                            supports_streaming: model.supportsStreaming,
                            supports_vision: model.supportsVision,
                            supports_tools: model.supportsTools,
                            supports_json_mode: model.supportsJSONMode,
                            cost_per_1k_in: nil,
                            cost_per_1k_out: nil,
                            default_reasoning_effort: model.defaultReasoningEffort,
                            supported_reasoning_efforts: model.supportedReasoningEfforts,
                            supports_fast: model.supportsFast,
                            controls_note: model.controlsNote,
                            offered: model.offered,
                            offer_note: model.offerNote
                        )
                    }
                )
            }
            return (providers, MacSnapshotRead(revision: catalog.routingRevision, value: catalog.surfaces))
        }.result
        guard !Task.isCancelled, isCurrent(), lifecycle == lifecycleGeneration,
              pairing == pairingStore?.iCloudPairingSecret else { return false }
        switch result {
        case .success(let (providers, surfaceModels)):
            applyProviderState(providers: providers, surfaceModels: surfaceModels)
            noteRefreshSucceeded()
            return true
        case .failure(let error):
            syncError = "Provider catalog sync failed: \(error.localizedDescription)"
            return false
        }
    }

    func applyModelRevision(_ revision: Double, selection: NAProviderSurfaceSelection?, for surface: String, conflict: Bool = false) {
        if surface == "ios", conflict || surfaceModelRevisions[surface] != revision || surfaceModels[surface] != selection {
            ChatChoices.discardModelEdits(in: pageSessions, revision: surfaceModelRevisions[surface].map { String($0) } ?? "")
        }
        surfaceModelRevisions[surface] = revision
    }

    func applyProviderState(providers nextProviders: [ProviderInfo]?, surfaceModels incoming: MacSnapshotRead<[String: NAProviderSurfaceSelection]>?) {
        if let nextProviders, providers != nextProviders { providers = nextProviders }
        guard let incoming else { return }
        var next = surfaceModels
        for surface in Set(next.keys).union(incoming.value.keys)
        where incoming.revision >= (surfaceModelRevisions[surface] ?? 0) {
            applyModelRevision(incoming.revision, selection: incoming.value[surface], for: surface)
            next[surface] = incoming.value[surface]
        }
        for (surface, newPref) in next {
            guard let prev = surfaceModels[surface], prev.model != newPref.model else { continue }
            let changeMessage = switch ProviderSurfaceLabel.presentation(for: surface) {
            case .named(let surfaceName): "Mac changed the model for \(surfaceName)"
            default: "Mac changed a model"
            }
            let modelName = providers
                .filter { newPref.providerID == nil || $0.provider_id == newPref.providerID }
                .flatMap(\.models).first { $0.id == newPref.model }?
                .name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let modelName, !modelName.isEmpty, modelName != newPref.model {
                SystemToastCenter.shared.push(info: "\(changeMessage) to \(modelName).")
            } else {
                SystemToastCenter.shared.push(info: "\(changeMessage).")
            }
        }
        if surfaceModels != next { surfaceModels = next }
    }

    @discardableResult
    func refreshProviderControlsSnapshot() async -> (outcome: ProviderControlsRefreshOutcome, feedbackMessage: String?) {
        guard let snapshotDir else { return (.unavailable, ProviderControlsRefreshOutcome.unavailable.feedbackMessage(damage: nil)) }
        let lifecycle = lifecycleGeneration
        async let latestProviders: SnapshotReading<[ProviderInfo]> = Self.loadSnapshot(named: "providers.json", in: snapshotDir)
        async let latestTrust = readTrustSnapshot(in: snapshotDir, lifecycle: lifecycle)
        async let latestSurfaceModels: SnapshotReading<MacSnapshotRead<[String: NAProviderSurfaceSelection]>> = Self.loadSnapshot(
            named: "model_preferences.json", in: snapshotDir)
        let (providerRead, trustRead, surfaceModelRead) = await (latestProviders, latestTrust, latestSurfaceModels)
        guard lifecycle == lifecycleGeneration, !Task.isCancelled else {
            return (.superseded, ProviderControlsRefreshOutcome.superseded.feedbackMessage(damage: nil))
        }
        let providerRows = acceptSnapshot(providerRead, named: "providers.json")
        let trustRow = trustRead.value
        let surfaceModelRows = acceptSnapshot(surfaceModelRead, named: "model_preferences.json")
        applyProviderState(providers: providerRows, surfaceModels: surfaceModelRows)
        let outcome: ProviderControlsRefreshOutcome = providerRows != nil && trustRow != nil && surfaceModelRows != nil
            ? .refreshed : (providerRows != nil || trustRow != nil || surfaceModelRows != nil ? .partial : .unavailable)
        let feedback = outcome.feedbackMessage(damage: snapshotHealth.damageSentence(for: ProviderControlsRefreshOutcome.filenames))
        if outcome == .refreshed { noteRefreshSucceeded(files: ProviderControlsRefreshOutcome.filenames) }
        else { syncError = feedback }
        return (outcome, feedback)
    }
}
