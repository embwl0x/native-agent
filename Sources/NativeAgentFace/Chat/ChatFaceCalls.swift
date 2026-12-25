import AppKit
import Foundation
import NativeAgentShared
// Blueprint: | `ChatFaceCalls.swift` | Mounted conversation, detached-window, composer and acknowledged chat-draft reverse calls, what the user hands over from outside, what waits on them and a reply typed into a notification |

@MainActor
extension AppModel {
    func installChatFaceCalls(on router: FaceCallRouter) {
        DetachedChatWindowController.shared.attach(appModel: self)
        if !FaceAppDelegate.comesQuietly || !WindowSuccession.shared.seated || ApplicationLifetime.shared.visiblePageInput != nil {
            DetachedChatWindowController.shared.restoreFromPersist()
        }
        router.register({ [weak self] call in
            guard let self else { throw FaceWireError.disconnected }
            switch call {
            case .openConversation(let session, let message):
                let opening = openConversation(session, userInitiated: false)
                pendingChatReveal = message.map { TranscriptReveal(session: session, message: $0, passage: nil) }
                ApplicationLifetime.shared.request(.sidebar(.chat))
                do { _ = try await opening.value } catch {
                    return .failed(WireFailure(code: "conversation_open_failed", message: error.localizedDescription, cause: nil, effects: .unknown))
                }
                return .acknowledged
            case .readDetachedConversations:
                return .detachedSessions(DetachedChatWindowController.shared.detachedSessionIDs)
            case .readComposer(let session): return .composer(readFaceComposer(session: session))
            case .readComposerControls(let turn):
                let shell = QuietSelfAdmin.shared.composerCards
                let rows = shell.map { shell in
                    shell.activePane == nil ? [] : [shell.paneReadLine] + shell.rows.map { $0.label + ($0.isSelected ? " — selected" : "") }
                } ?? []
                return .composerControls(.init(openCard: shell?.activePane?.rawValue, rows: rows,
                    workPaneClosed: turn.map { WorkPaneState.shared.userClosed(turnID: $0) }))
            case .editComposer(let request): return .composerEdit(editFaceComposer(request))
            case .clearAcceptedComposer(let request): return .composerEdit(clearFaceAcceptedComposer(request))
            case .openComposerCard(let name): return QuietComposerCommands.openFaceCard(name)
            case .closeComposerCard: return QuietComposerCommands.closeFaceCard()
            case .handOver(let handed): return .summoned(await take(handed))
            case .showWaiting:
                showWaiting()
                return .acknowledged
            case .replyToBanner(let reply):
                if let refusal = await answer(reply) {
                    return .refused(refusal as? WireFailure ?? WireFailure(code: "reply_not_sent", message: refusal.localizedDescription, cause: nil, effects: .none))
                }
                return .acknowledged
            case .prepareChatDraft(let text): return .composerEdit(try await prepareChatDraft(text))
            default: return nil
            }
        }, disconnect: {})
    }
}
