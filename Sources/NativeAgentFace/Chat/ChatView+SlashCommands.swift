import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `ChatView+SlashCommands.swift` | Draft-preserving sends and slash command dispatch |

enum ChatSlashPage: Equatable, Sendable {
    case page(SidebarItem)
    case connector(String)
    case memories(query: String, choosingToForget: Bool)
}

extension ChatView {
    var isSavingComposerChoice: Bool { appModel.providerSavingChatBrain || composerCardState.savingChoice }

    func send() {
        guard draft.hasVisibleText || !pendingAttachments.isEmpty || !voiceSessionId.isEmpty else { return }
        guard !isCapturing else { showToast("Screen capture is still in progress"); return }
        guard !isSavingComposerChoice else { showToast("The Chat model choice is still being saved"); return }
        let message = text
        switch ChatSlashCommandRouting.decide(text: message, supportsDispatch: true) {
        case .dispatch(let command): handleSlashCommand(command); return
        case .unknownCommand(let command): showToast(ChatSlashCommandRouting.unknownMessage(command: command)); return
        case .unsupportedHere(let command): showToast(ChatSlashCommandRouting.unsupportedMessage(command: command)); return
        case .sendAsMessage: break
        }
        if !voiceSessionId.isEmpty {
            Task { @MainActor in if await finishDictation() { send() } }
            return
        }
        let session = appModel.activeChatSessionId
        let submitted = appModel.readFaceComposer(session: session)
        appModel.sendComposer(submitted, text: message) { showToast($0) }
        endDictation()
        transcriptLatestRequest &+= 1
    }

    func handleSlashCommand(_ raw: String) {
        guard !isSubmittingSend else { return }
        guard !isCapturing else { showToast("Screen capture is still in progress"); return }
        let parts = raw.split(whereSeparator: \.isWhitespace)
        guard let name = parts.first.map(String.init), let route = ChatSlashCommandRegistry.descriptor(named: name)?.route else {
            showToast(ChatSlashCommandRouting.unknownMessage(command: raw))
            return
        }
        let argument = String(raw.drop { $0.isWhitespace }.drop { !$0.isWhitespace }.drop { $0.isWhitespace })
        switch route {
        case .settings, .helpers, .agents, .today, .desk, .forget, .voice, .context:
            guard argument.isEmpty else { showToast("/" + name + " takes no arguments"); return }
        default: break
        }
        let captured = text, session = appModel.activeChatSessionId, editedAt = draftEditedAt
        switch route {
        case .voice:
            clearSuccessfulSlashCommandDraft(captured, sessionId: session, editedAt: editedAt)
            toggleVoice()
            return
        case .context:
            guard composerCardState.open(.context) else { showToast("Context receipt isn't available in this composer."); return }
            clearSuccessfulSlashCommandDraft(captured, sessionId: session, editedAt: editedAt)
            return
        case .clear:
            clearConfirmation.request(sessionId: session)
            clearSuccessfulSlashCommandDraft(captured, sessionId: session, editedAt: editedAt)
            return
        case .export:
            exportCurrentChat { clearSuccessfulSlashCommandDraft(captured, sessionId: session, editedAt: editedAt) }
            return
        case .tools:
            ApplicationLifetime.shared.request(.sidebar(.capabilities))
        case .settings, .connect, .helpers, .agents, .today, .desk, .memory, .forget:
            let page: ChatSlashPage
            switch route {
            case .settings: page = .page(.settings)
            case .helpers: page = .page(.bots)
            case .agents: page = .page(.connectors)
            case .today: page = .page(.activity)
            case .desk: page = .page(.desk)
            case .memory, .forget: page = .memories(query: argument, choosingToForget: route == .forget)
            case .connect:
                let service = ConnectorSetup.canonicalID(argument)
                switch service {
                case "", "telegram", "iphone": page = .page(.connectors)
                default:
                    guard ConnectorWizardSetupRoute.resolve(provider: service) != .unavailable else {
                        showToast("Setup for ‘" + argument + "’ isn't available through /connect. Use /connect to see connections.")
                        return
                    }
                    page = .connector(service)
                }
            default: return
            }
            endDictation()
            composerCardState.dismiss()
            ApplicationLifetime.shared.request(.chatShortcut(page))
        default:
            performSlashMutation(route, argument: argument, captured: captured, session: session, editedAt: editedAt)
            return
        }
        clearSuccessfulSlashCommandDraft(captured, sessionId: session, editedAt: editedAt)
    }

    private func performSlashMutation(_ route: ChatSlashCommandRoute, argument: String, captured: String, session: String, editedAt: Date) {
        guard appModel.beginChatSubmission(session) else { return }
        Task { @MainActor in
            defer { appModel.endChatSubmission(session) }
            await appModel.performSlashMutation(route, argument: argument, session: session, sent: captured, editedAt: editedAt) { showToast($0) }
        }
    }

    func clearSuccessfulSlashCommandDraft(_ command: String, sessionId: String, editedAt: Date) {
        guard appModel.composerDraft(for: sessionId).text == command else { return }
        appModel.clearChatDraftAfterSend(command, sessionId: sessionId, editedAt: editedAt)
    }
}

extension ChatSlashPage {
    @MainActor @ViewBuilder
    func content(close: @escaping () -> Void) -> some View {
        switch self {
        case .page(let item): ShellPageContent(item: item)
        case .connector(let service): ConnectorWizardView(provider: service, onDismiss: close)
        case .memories(let query, let choosingToForget):
            ShellPageFrame(title: "Memories", subtitle: choosingToForget
                           ? "Choose a memory and use ‘Forget this…’ to confirm." : nil) {
                FacePageView(page: "memories").modifier(MemoriesFaceNavigation(initialQuery: query))
            }
        }
    }
}
