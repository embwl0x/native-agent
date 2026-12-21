import SenseCore
import Foundation
import NativeAgentShared
import MindCore
import ProviderRouting
// Blueprint: | `NativeAgentEngine+PersonalityMinds.swift` | Personality's levers: Memory and mind (`personality.mind`, a group transaction) and Reset identity (`personality.reset`, the onboarding reset), and the owner code behind both |

extension NativeAgentEngine {
    func personalityMinds() async -> PartFace.Section {
        do {
            let snapshot = try await providers.routing.checkedProviderSnapshot()
            let connections = try ProvidersFacade.connections(from: snapshot)
            let surface = NativeCognitionRuntime.studioWanderSurface
            let preference = snapshot.routing.preferences[surface]
            let providerID = snapshot.routing.activeProviders[surface]
            var options = try connections.filter { $0.auth_status.eligible }.flatMap { provider in
                let models = provider.offeredModels.filter { $0.supported_reasoning_efforts != nil }
                let split = ChatComposerModelGroup.splitsByVendor(models.map(\.id))
                return try models.map { model in
                    PartFace.Control.Option(id: try personalityMindID(provider.provider_id, model.id),
                        label: provider.shownName + " · " + model.name,
                        path: ChatComposerModelGroup.menuPath(account: provider.shownName, modelID: model.id,
                                                             name: model.name, splitByVendor: split))
                }
            }
            let selected: String?
            if let providerID, let preference {
                selected = try personalityMindID(providerID, preference.model)
            } else { selected = nil }
            let savedAccount = providerID.map { id in connections.first { $0.provider_id == id }?.shownName ?? id }
            let saved = [savedAccount, preference?.model].compactMap { $0 }.joined(separator: " · ")
            let unoffered = selected.map { id in !options.contains { $0.id == id } } ?? false
            let savedRow = connections.first { $0.provider_id == providerID }?.models.first { $0.id == preference?.model }
            let awaitingList = savedRow.map { !$0.isOffered } ?? false
            let unavailable = unoffered && !awaitingList
            if unoffered, let selected, !options.isEmpty || savedRow != nil {
                options.insert(.init(id: selected, label: saved + " (" + (savedRow?.offer_note ?? "saved; unavailable") + ")"), at: 0)
            }
            let savedState = awaitingList ? savedRow?.offer_note.map { " (\($0))" } ?? "" : unavailable ? " (unavailable)" : ""
            let pickerShowsSaved = selected.map { id in options.contains { $0.id == id } } ?? false
            var rows = [PartFace.Row(id: "mind", title: ProviderSurfaceGroups.mind.title,
                detail: options.isEmpty ? "No selectable models are available. Connect or refresh a provider."
                    : ProviderSurfaceGroups.mind.caption,
                value: saved.isEmpty ? "No saved selection" : pickerShowsSaved ? nil : saved + savedState, tone: unavailable ? .attention : nil,
                control: options.isEmpty ? nil : .choice(options, selected: selected, call: PartFace.Call("personality.mind")))]
            for provider in connections where provider.auth_status.eligible || provider.provider_id == providerID {
                if let note = provider.models_note, !note.isEmpty {
                    rows.append(.init(id: "mind-catalog:" + provider.provider_id, title: provider.shownName, detail: note,
                                      tone: provider.offeredModels.isEmpty ? .attention : nil))
                }
            }
            rows.append(.init(id: "mind-providers", title: "Thinking, Fast and each activity",
                detail: "Providers holds Memory and mind's thinking level, Fast, Same as Chat, each activity's account and every account's readiness.",
                open: "page:providers"))
            return .init(id: "minds", title: "My minds", style: .values, rows: rows)
        } catch { return personalityIssue("minds", title: "My minds", error: error) }
    }

    func personalityResetLever() -> PartFace.Section {
        .init(id: "reset", title: "Reset identity", style: .list, rows: [
            .init(id: "reset", title: "Identity documents",
                detail: "SOUL, VOICE, USER, GROWTH and AGENTS leave mind; what they held stays in its history. The onboarding wizard appears next launch.",
                actions: [.init(id: "reset", label: "Reset identity", role: .destructive, doors: ["mac"], call: PartFace.Call("personality.reset"))])
        ])
    }

    func personalityResetUnavailable(_ unread: Error?) -> PartFace.Section {
        let row: PartFace.Row
        if let unread {
            row = .init(id: "reset-unavailable", title: "Reset is unavailable until the saved identity documents have been read.",
                detail: unread.localizedDescription, tone: .failed)
        } else {
            row = .init(id: "reset-unavailable", title: "There is no saved identity to reset.", tone: .quiet)
        }
        return .init(id: "reset", title: "Reset identity", style: .list, rows: [row])
    }

    @MainActor func personalityReset() async throws -> String {
        let result = try await resetOnboarding(confirm: true, resident: self)
        guard result.ok else {
            throw PartCallError(code: "reset_failed",
                message: "The identity documents were not reset: " + (result.error ?? "the reset owner gave no reason."))
        }
        return "Reset complete. The onboarding wizard appears next launch."
    }

    @MainActor func personalityMindChoice(_ value: String?) async throws -> @MainActor () async throws -> String {
        guard let value, !value.isEmpty else {
            throw PartCallError(code: "unknown_action", message: "Choose an offered Memory and mind model.")
        }
        let snapshot = try await providers.routing.checkedProviderSnapshot()
        let connections = try ProvidersFacade.connections(from: snapshot)
        for provider in connections where provider.auth_status.eligible {
            for model in provider.models where model.supported_reasoning_efforts != nil {
                guard try personalityMindID(provider.provider_id, model.id) == value else { continue }
                let slot = NativeCognitionRuntime.studioWanderSurface
                let held = snapshot.routing.activeProviders[slot] == provider.provider_id ? snapshot.routing.preferences[slot]?.model : nil
                guard ModelSlot.mayHold(model.id, row: model, savedInSlot: held) else {
                    throw PartCallError(code: "model_unavailable",
                        message: ModelSlot.refusal(note: provider.models_note, accountName: provider.display_name))
                }
                let preference = snapshot.routing.preferences[NativeCognitionRuntime.studioWanderSurface]
                return { [self] in
                    _ = try await saveProviderGroupSelection(group: ProviderSurfaceGroups.mind,
                        providerID: provider.provider_id, model: model.id,
                        reasoningEffort: ProvidersFacade.normalizedReasoningEffort(providers: connections,
                            providerID: provider.provider_id, model: model.id, selected: preference?.reasoningEffort ?? ""),
                        serviceTier: preference?.serviceTier)
                    return "Memory and mind → \(model.id) saved"
                }
            }
        }
        throw PartCallError(code: "model_unavailable",
            message: "That model is no longer offered by a ready provider. Refresh Providers before choosing again.")
    }

    private func personalityMindID(_ provider: String, _ model: String) throws -> String {
        String(decoding: try JSONEncoder().encode([provider, model]), as: UTF8.self)
    }
}
