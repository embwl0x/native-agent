import SwiftUI
import Foundation
import NativeAgentShared
// Blueprint: | `ChatChoices.swift` | The chat's options as forms over the Mac's model choice and this phone's file access, and both as every send from this phone carries them (`phone`) |

extension ChatRuntimeControls {
    static let fileAccessKey = "chatFileAccess"

    @MainActor static var phone: ChatRuntimeControls { phone(fileAccess: UserDefaults.standard.string(forKey: fileAccessKey) ?? "auto") }

    @MainActor static func phone(fileAccess: String) -> ChatRuntimeControls {
        let chosen = iCloudSyncEngine.shared.surfaceModels["ios"]
        return .init(model: chosen?.model ?? "", reasoningEffort: chosen?.reasoningEffort ?? "high",
                     serviceTier: chosen?.serviceTier == "priority" ? "priority" : "default",
                     fileAccess: ICloudChatFileAccessPolicy.normalized(fileAccess), providerId: chosen?.providerID ?? "")
    }
}

struct ChatChoices: View {
    private let sync = iCloudSyncEngine.shared
    @AppStorage(ChatRuntimeControls.fileAccessKey) private var selectedFileAccess = "auto"

    private var selectedModel: String { sync.surfaceModels["ios"]?.model ?? "" }
    private var selectedProviderId: String { sync.surfaceModels["ios"]?.providerID ?? "" }
    private var selectedReasoningEffort: String { sync.surfaceModels["ios"]?.reasoningEffort ?? "high" }
    private var selectedFastMode: Bool { sync.surfaceModels["ios"]?.serviceTier == "priority" }
    private static let page = "phone-chat-options"
    private var choicesSession: FacePageSession { sync.pageSessions.page(Self.page) }
    private var revision: String { sync.surfaceModelRevisions["ios"].map { String($0) } ?? "" }

    private enum Choice: String, CaseIterable {
        case model, effort, tier, files

        func section(_ revision: String) -> String { self == .files ? rawValue : rawValue + ":" + revision }

        func form(_ revision: String, label: String, value: String, options: [PartFace.Control.Option]) -> PartFace.Block {
            .init(kind: "form", key: rawValue, revision: self == .files ? nil : revision,
                  fields: [.init(id: "value", label: label, kind: "choice", value: .string(value), required: true, options: options)])
        }
    }

    static func discardModelEdits(in pages: FacePageSessions, revision: String) {
        let session = pages.page(page)
        for choice in Choice.allCases where choice != .files {
            let form = choice.form(revision, label: choice.rawValue, value: "", options: [])
            session.clearForm(form, section: "face:" + choice.section(revision))
        }
    }

    var body: some View {
        FaceView(face: choicesFace, door: choicesDoor, session: choicesSession)
    }

    private struct ModelChoice {
        let provider: String
        let model: String
        let label: String
        var path: [String]? = nil
        var id: String { "\(provider.utf8.count):" + provider + model }
    }

    private var modelChoices: [ModelChoice] {
        sync.providers.filter { $0.auth_status.eligible }.flatMap { provider in
            let byID = Dictionary(provider.models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var models = Set(provider.offeredModels.map(\.id).filter { !$0.isEmpty })
            if provider.provider_id == selectedProviderId, !selectedModel.isEmpty { models.insert(selectedModel) }
            let split = ChatComposerModelGroup.splitsByVendor(Array(models))
            return models.sorted().map { model in
                let name = byID[model]?.menuName ?? model
                let path = ChatComposerModelGroup.menuPath(account: provider.shownName, modelID: model, name: name, splitByVendor: split)
                return ModelChoice(provider: provider.provider_id, model: model,
                    label: provider.shownName + " · " + name, path: split ? path : nil)
            }
        }
    }

    private var modelInfo: ProviderModelInfo? {
        sync.providers.first(where: { $0.provider_id == selectedProviderId })?.models.first(where: { $0.id == selectedModel })
    }

    private func choiceSection(_ choice: Choice, label: String, value: String, options: [PartFace.Control.Option]) -> PartFace.Section {
        var form = choice.form(revision, label: label, value: value, options: options)
        form.submit = [.init(id: "save", label: "Set " + label.lowercased(), call: .init("phone.chat." + choice.rawValue, [
            "provider": .string(selectedProviderId), "model": .string(selectedModel),
            "effort": .string(selectedReasoningEffort), "tier": .string(selectedFastMode ? "priority" : "default")
        ]), unavailable: options.isEmpty ? "Read the current model catalog before choosing." : nil)]
        return .init(id: choice.section(revision), rows: [], block: form)
    }

    private var choicesFace: PartFace {
        let selected = ModelChoice(provider: selectedProviderId, model: selectedModel, label: "").id
        let efforts = (modelInfo?.supported_reasoning_efforts ?? []).map { effort in
            PartFace.Control.Option(id: effort, label: defaultReasoningEffortOptions.first(where: { $0.id == effort })?.label ?? effort.capitalized)
        }
        var tiers = [PartFace.Control.Option(id: "default", label: "Normal")]
        if modelInfo?.supports_fast == true { tiers.append(.init(id: "priority", label: "Fast")) }
        return .init(sections: [
            choiceSection(.model, label: "Model", value: selected, options: modelChoices.map { .init(id: $0.id, label: $0.label, path: $0.path) }),
            choiceSection(.effort, label: "Thinking", value: selectedReasoningEffort, options: efforts),
            choiceSection(.tier, label: "Speed", value: selectedFastMode ? "priority" : "default", options: tiers),
            choiceSection(.files, label: "File access", value: ICloudChatFileAccessPolicy.normalized(selectedFileAccess),
                options: ICloudChatFileAccessPolicy.Mode.allCases.compactMap { mode in
                    switch mode {
                    case .auto: .init(id: mode.rawValue, label: "Auto")
                    case .readOnly: .init(id: mode.rawValue, label: "Read only")
                    case .workspace: .init(id: mode.rawValue, label: "Workspace")
                    case .full: .init(id: mode.rawValue, label: "Full Mac")
                    case .none: nil
                    }
                }),
            .init(id: "catalog", rows: [.init(id: "refresh", title: "Models", actions: [
                .init(id: "refresh", label: "Refresh Models", call: .init("phone.chat.refresh"))
            ])])
        ])
    }

    private var choicesDoor: ClosureFaceDoor {
        ClosureFaceDoor(open: { _ in }, cancellationLabel: "Cancel waiting", waitingOn: "the Mac's model selection") { submission in
            do {
                if submission.checking || submission.expectedCall.action == "phone.chat.refresh" {
                    let result = await sync.refreshProviderControlsSnapshot()
                    guard result.outcome == .refreshed else {
                        throw choiceFailure(result.feedbackMessage ?? "The Mac's model controls could not be read.")
                    }
                    if submission.expectedCall.action == "phone.chat.refresh" {
                        return .init(words: "Model catalog refreshed.", effects: .none, accepted: true)
                    }
                    let current: String?
                    switch submission.expectedCall.action {
                    case "phone.chat.model": current = ModelChoice(provider: selectedProviderId, model: selectedModel, label: "").id
                    case "phone.chat.effort": current = selectedReasoningEffort
                    case "phone.chat.tier": current = selectedFastMode ? "priority" : "default"
                    case "phone.chat.files": current = ICloudChatFileAccessPolicy.normalized(selectedFileAccess)
                    default: current = nil
                    }
                    guard let current, submission.values?["value"] == .string(current) else {
                        return .init(words: "The current choice does not confirm the submitted change. Read the choices above.", effects: .unknown)
                    }
                    return .init(words: "The current choice confirms this change.", effects: .known, accepted: true,
                        committed: [.init(id: "value", value: .string(current))])
                }
                guard let value = submission.values?["value"]?.stringValue else { throw choiceFailure("Choose an offered chat option.") }
                if submission.expectedCall.action == "phone.chat.files" {
                    guard ICloudChatFileAccessPolicy.Mode.allCases.contains(where: { $0 != .none && $0.rawValue == value }) else {
                        throw choiceFailure("Choose an offered file access mode.")
                    }
                    if selectedFileAccess != value { selectedFileAccess = value }
                    return .init(effects: .known, accepted: true, committed: [.init(id: "value", value: .string(value))])
                }
                let args = submission.expectedCall.args
                guard let rawRevision = submission.formRevision, let revision = Double(rawRevision),
                      revision == sync.surfaceModelRevisions["ios"],
                      let provider = args["provider"]?.stringValue, let model = args["model"]?.stringValue,
                      let effort = args["effort"]?.stringValue, let tier = args["tier"]?.stringValue,
                      provider == selectedProviderId, model == selectedModel, effort == selectedReasoningEffort,
                      tier == (selectedFastMode ? "priority" : "default") else {
                    if submission.formRevision == self.revision { Self.discardModelEdits(in: sync.pageSessions, revision: self.revision) }
                    throw choiceFailure("I couldn’t save that edit because the Mac’s model selection changed. Choose again.")
                }
                let edit: ChatChoiceEdit
                var pickedProvider = provider, pickedModel = model, pickedEffort = effort, pickedTier = tier
                switch submission.expectedCall.action {
                case "phone.chat.model":
                    guard let choice = modelChoices.first(where: { $0.id == value }) else { throw choiceFailure("That model is unavailable.") }
                    edit = .selection
                    pickedProvider = choice.provider; pickedModel = choice.model
                case "phone.chat.effort":
                    guard modelInfo?.supported_reasoning_efforts?.contains(value) == true else {
                        throw choiceFailure("That thinking level is unavailable.")
                    }
                    edit = .reasoning
                    pickedEffort = value
                case "phone.chat.tier":
                    guard value == "default" || value == "priority" && modelInfo?.supports_fast == true else {
                        throw choiceFailure("Fast mode is unavailable for this model.")
                    }
                    edit = .fast
                    pickedTier = value
                default: throw choiceFailure("This chat option is unavailable.")
                }
                if pickedProvider != provider || pickedModel != model || pickedEffort != effort || pickedTier != tier {
                    let baseline = ProviderTurnChoice(provider: provider, model: model, reasoningEffort: effort, fast: tier == "priority")
                    let choice = ProviderTurnChoice(provider: pickedProvider, model: pickedModel,
                        reasoningEffort: pickedEffort, fast: pickedTier == "priority")
                    try await sync.configureSurfaceSelection(.init(choice: choice, expectedBaseline: baseline,
                        expectedRevision: revision, edit: edit))
                }
                return .init(words: "Chat option saved.", effects: .known, accepted: true, committed: [.init(id: "value", value: .string(value))])
            } catch { return .phoneFailure(error) }
        }
    }

    private func choiceFailure(_ words: String) -> WireFailure {
        .init(code: "chat_choice_unavailable", message: words, cause: nil, effects: .none)
    }
}
