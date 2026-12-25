import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+ChatChoice.swift` | `ChatChoicePick`: a model, thinking level or Fast picked in any window or by a command, held from the pick until it is saved, so every composer shows it and waits for it; one checked write at a time |

enum ChatChoicePick: Equatable {
    case model(String, provider: String?)
    case effort(String)
    case fast(Bool)

    init?(_ route: ChatSlashCommandRoute, _ argument: String) {
        switch route {
        case .model where !argument.isEmpty: self = .model(argument, provider: nil)
        case .think: self = .effort(argument.lowercased())
        case .fast: self = .fast(argument.lowercased() == "on")
        default: return nil
        }
    }

    var words: String {
        switch self {
        case .model: "save the Chat model"
        case .effort: "save the thinking level"
        case .fast: "save Fast mode"
        }
    }

    fileprivate func write(over choice: ProviderTurnChoice, revision: Double) -> ChatChoiceWrite {
        let picked: ProviderTurnChoice, edit: ChatChoiceEdit
        switch self {
        case .model(let model, let provider):
            picked = .init(provider: provider ?? choice.provider, model: model, reasoningEffort: choice.reasoningEffort, fast: choice.fast)
            edit = .selection
        case .effort(let effort):
            picked = .init(provider: choice.provider, model: choice.model, reasoningEffort: effort, fast: choice.fast)
            edit = .reasoning
        case .fast(let on):
            picked = .init(provider: choice.provider, model: choice.model, reasoningEffort: choice.reasoningEffort, fast: on)
            edit = .fast
        }
        return ChatChoiceWrite(choice: picked, expectedBaseline: choice, expectedRevision: revision, edit: edit)
    }
}

struct ChatChoiceChange: Identifiable, Equatable {
    var id = UUID().uuidString
    var session: String
    let pick: ChatChoicePick
}

@MainActor
extension AppModel {
    var savingChatChoice: Bool { !chatChoices.isEmpty || providerSavingChatBrain }

    func pendingModel(in session: String) -> String? {
        newestPick(in: session) { if case .model(let model, let provider) = $0 { (provider ?? displayedChatProvider) + ":" + model } else { nil } }
    }

    func pendingEffort(in session: String) -> String? {
        newestPick(in: session) { if case .effort(let effort) = $0 { effort } else { nil } }
    }

    func pendingFast(in session: String) -> Bool? {
        newestPick(in: session) { if case .fast(let on) = $0 { on } else { nil } }
    }

    private func newestPick<Choice>(in session: String, _ read: (ChatChoicePick) -> Choice?) -> Choice? {
        for change in chatChoices.reversed() where change.session == session {
            if let choice = read(change.pick) { return choice }
        }
        return nil
    }

    func pickChoice(_ pick: ChatChoicePick, in session: String, failed: @escaping @MainActor (String) -> Void) {
        let change = ChatChoiceChange(session: session, pick: pick)
        let opening = chatPlaces[session]?.opening
        chatChoices.append(change)
        Task { @MainActor in
            defer { chatChoices.removeAll { $0.id == change.id } }
            do { _ = try await saveChoice(pick, in: openedConversation(session, by: opening)) }
            catch { failed(FaceActionFeedback.message(error, action: pick.words)) }
        }
    }

    func saveChoice(_ pick: ChatChoicePick?, in session: String) async throws -> ProviderTurnChoice {
        let earlier = chatChoiceTail
        let saving = Task { @MainActor in
            _ = await earlier?.result
            return try await writeChoice(pick, in: session)
        }
        chatChoiceTail = saving
        return try await saving.value
    }

    private func writeChoice(_ pick: ChatChoicePick?, in session: String) async throws -> ProviderTurnChoice {
        let read = PageActRequest(page: "providers", row: session, action: "read_chat_choice", value: nil, expectedRevision: nil, expectedCall: nil)
        guard case .provider(let settings) = try await checkedFaceAct(.pageAct(read)),
              let choice = settings.chatChoice, let revision = settings.snapshot?.routing.revision else {
            throw chatProtocolFailure("the current Chat choice and its revision.")
        }
        guard let write = pick?.write(over: choice, revision: revision), write.choice != choice else { return choice }
        guard case .provider(let saved) = try await checkedFaceAct(.saveChatChoice(write)), let committed = saved.chatChoice else {
            throw chatProtocolFailure("the saved model choice.")
        }
        return committed
    }
}
