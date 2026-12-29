import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `ChatView+SlashCommands.swift` | The main chat's send, and what each slash command does |

enum ChatSlashPage: Equatable, Sendable {
    case page(SidebarItem)
    case connector(String)
    case memories(query: String, choosingToForget: Bool)
}

extension ChatView {
    func send() {
        let session = appModel.activeChatSessionId
        appModel.submitComposer(in: session, owner: voiceOwner,
                                while: { appModel.activeChatSessionId == session && chatPageIsVisible },
                                command: { handleSlashCommand($0) }, sent: transcriptHandle.afterSend(in: session))
    }

    func handleSlashCommand(_ raw: String) {
        let parts = raw.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let name = parts.first.map(String.init), let route = ChatSlashCommandRegistry.descriptor(named: name)?.route else {
            draft.hold(because: ChatSlashCommandRouting.unknownMessage(command: raw))
            return
        }
        let argument = parts.count == 2 ? String(parts[1].drop { $0.isWhitespace }) : ""
        if let usage = AppModel.slashUsage(route, argument: argument) {
            draft.hold(because: usage)
            return
        }
        let captured = draft.text, session = appModel.activeChatSessionId, editedAt = draft.editedAt
        func clearDraft() { appModel.clearChatDraftAfterSend(captured, sessionId: session, editedAt: editedAt) }
        switch route {
        case .voice:
            clearDraft()
            toggleVoice()
            return
        case .context:
            guard composerCardState.open(.context) else { draft.hold(because: "Context receipt isn't available in this composer."); return }
            clearDraft()
            return
        case .clear:
            clearConfirmation.request(sessionId: session)
            clearDraft()
            return
        case .export:
            exportCurrentChat(onCommitted: clearDraft)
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
                        draft.hold(because: "/connect can't set up ‘" + argument + "’. Use /connect to see connections.")
                        return
                    }
                    page = .connector(service)
                }
            default: return
            }
            composerCardState.dismiss()
            ApplicationLifetime.shared.request(.chatShortcut(page))
        default:
            appModel.sendCommand(route, argument: argument, in: session)
            return
        }
        clearDraft()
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
