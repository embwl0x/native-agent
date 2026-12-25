import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ProviderFaceProjection.swift` | Publish prepared composer controls in order, rebuilding off main only for changed provider or catalog inputs |

struct ComposerMenuInputs: Sendable, Equatable {
    let providers: [ProviderInfo]
    let catalog: ModelCatalogResponse?

    init(_ settings: ProviderSettingsSnapshot?) {
        providers = settings?.providers ?? []
        catalog = settings?.catalog
    }
}

enum ProviderFaceChange: Sendable {
    case snapshot(ProviderSettingsSnapshot)
    case failure(String)
    case session(String, ProviderSessionPresentation, preparedWith: ComposerMenuInputs)
    case retireSessions
    case status(saving: Bool)
    case delivery(FaceDeliveryReceipt)
}

actor ProviderFaceProjection {
    private let feed: SettingsFeedProjection
    private let interactions: InlineInteractionCoordinator
    private var value = ProviderSettingsFace()

    init(feed: SettingsFeedProjection, interactions: InlineInteractionCoordinator) {
        self.interactions = interactions
        self.feed = feed
    }

    func consume(_ changes: AsyncStream<ProviderFaceChange>) async {
        for await change in changes {
            let previous = value
            var accountsChanged = false
            switch change {
            case .snapshot(let reading):
                let snapshot = reading.disclosedForFace()
                accountsChanged = value.snapshot?.providers != snapshot.providers || value.chatChoice != snapshot.selection(for: "chat")
                value.apply(snapshot: snapshot)
            case .failure(let detail):
                let disclosed = NativeAppSecretRedactor.redactText(detail)
                value.error = disclosed
                value.readiness = .unavailable(disclosed)
            case .session(let id, let session, let preparedWith):
                let current = ComposerMenuInputs(value.snapshot)
                value.sessions[id] = preparedWith == current ? session : session.prepared(with: current)
            case .retireSessions:
                value.sessions = [:]
            case .status(let saving):
                value.isSavingChatBrain = saving
            case .delivery(let receipt):
                await receipt.complete()
            }
            if previous != value { feed.updateProviders(value) }
            if accountsChanged { await interactions.settleProviderRequests() }
        }
    }
}

extension ProviderSettingsFace {
    mutating func apply(snapshot: ProviderSettingsSnapshot) {
        let menu = ComposerMenuInputs(snapshot)
        if !sessions.isEmpty, menu != ComposerMenuInputs(self.snapshot) {
            sessions = sessions.mapValues { $0.prepared(with: menu) }
        }
        self.snapshot = snapshot
        self.error = nil
        self.readiness = snapshot.readiness
        self.chatChoice = snapshot.selection(for: "chat")
    }
}

extension ProviderSessionPresentation {
    func prepared(with menu: ComposerMenuInputs) -> Self {
        let groups = ChatComposerModelGroup.groups(connections: menu.providers, catalog: menu.catalog,
                                                   providerID: choice?.provider ?? "", selectedModel: choice?.model)
        let labels = ProvidersFacade.effortLabels(menu.catalog)
        let models = Dictionary(groups.map { group in
            (group.id, Dictionary(group.models.map { model in
                (model.id, ProviderModelPresentation(model: model,
                    efforts: ProvidersFacade.reasoningOptions(model.supportedReasoningEfforts ?? [], labels: labels)))
            }, uniquingKeysWith: { first, _ in first }))
        }, uniquingKeysWith: { first, _ in first })
        return Self(controls: .init(contract: contract, choice: choice, providerGroups: groups, models: models),
                    context: context, error: error.map(NativeAppSecretRedactor.redactText))
    }
}

extension ProviderSettingsSnapshot {
    func disclosedForFace() -> Self {
        Self(routing: routing, providers: providers, catalog: catalog,
             catalogError: catalogError.map(NativeAppSecretRedactor.redactText), rowSet: rowSet,
             unavailableModels: unavailableModels, oauthStatuses: oauthStatuses, codexCLISessionOffer: codexCLISessionOffer)
    }
}
