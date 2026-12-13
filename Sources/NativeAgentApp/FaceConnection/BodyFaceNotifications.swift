import AppKit
import BodyRuntime
import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
import UserNotifications
// Blueprint: | `BodyFaceNotifications.swift` | Native notification effects retain their originating renderer and canonical body action owner; a card's notification lands on that card's transcript row |

enum NotificationPresentation {
    case approvals
    case conversation(String)
}

@MainActor
func handleFaceNotification(_ response: NotificationResponse, model: AppModel) async throws {
    guard response.action != UNNotificationDismissActionIdentifier else { return }
    let native = NativeAgentNotificationActions.Response(action: response.action, category: response.category,
        userInfo: response.route, text: response.text, title: response.title, body: response.body)
    if response.action == UNNotificationDefaultActionIdentifier,
       response.category != NativeAgentNotificationActions.approvalCategory {
        try await presentFaceNotification(native, target: try BodyFacePresentation.current(model: model))
        return
    }
    try await NativeAgentNotificationActions.settleFace(native, model: model)
}

@MainActor
func presentFaceNotification(_ native: NativeAgentNotificationActions.Response, target: BodyFacePresentation) async throws {
    let destination: FaceDestination
    if let session = native.sessionID {
        try await target.present(.openConversation(session: session, message: nil))
        return
    } else if let handle = native.deskHandle {
        destination = .init(page: "desk", item: handle, session: nil, message: nil)
    } else if let route = native.pageRoute {
        guard let page = FaceDestination(notificationPageRoute: route) else { throw FaceWireError.invalidFeedOrder }
        destination = page
    } else if let card = native.route[NativeAgentNotificationRoute.cardKey] {
        let engine = target.model.engine
        guard let raised = try await ForPerson.at(engine.dataRoot).matter("interaction:" + card)?.evidence
            .first(where: { $0.source.hasPrefix(Matter.conversations) }) else {
            throw PartCallError(code: "card_unavailable", message: "This card is no longer kept, so it has no conversation to open.")
        }
        let session = String(raised.source.dropFirst(Matter.conversations.count))
        let row = try await engine.interactions.checkedInteractionsByRow(sessionID: session).get()
            .first { $0.interaction.id == card }?.rowID
        try await target.present(.openConversation(session: session, message: row))
        return
    } else {
        destination = .init(page: "chat", item: nil, session: nil, message: nil)
    }
    try await target.present(.navigate(.init(destination: destination, policy: .foreground)))
}

@MainActor
func presentNotificationOutcome(_ pending: NotificationPresentation?, response: NativeAgentNotificationActions.Response,
                                failed: Bool) async {
    switch pending {
    case .approvals:
        _ = ApplicationLifetime.shared.request(.activity(.approvals))
    case .conversation(let session):
        await NativeAgentNotificationActions.openConversation(session)
    case nil:
        guard failed else { return }
        _ = ApplicationLifetime.shared.request(
            response.category == NativeAgentNotificationActions.approvalCategory ? .activity(.approvals) : .sidebar(.chat))
    }
}

@MainActor
func runNotificationSettlement(_ native: NativeAgentNotificationActions.Response, model: AppModel?,
                               onPresent: (NotificationPresentation) -> Void) async throws {
    guard let model else {
        switch (native.category, native.action) {
        case (NativeAgentNotificationActions.approvalCategory, NativeAgentNotificationActions.approve),
             (NativeAgentNotificationActions.approvalCategory, NativeAgentNotificationActions.deny):
            throw NativeAgentNotificationActions.notificationError("Approvals are not ready. Open NativeAgent to review the request.")
        case (NativeAgentNotificationActions.messageCategory, NativeAgentNotificationActions.reply):
            throw NativeAgentNotificationActions.notificationError("Chat is not ready or the reply is empty. Open NativeAgent to reply.")
        default:
            return
        }
    }
    try await model.engine.handleNotificationAction(native, showApprovals: {
        onPresent(.approvals)
    }, openConversation: { session in
        onPresent(.conversation(session))
    }, resolveApproval: { id, decision in
        await ApprovalDecisionAction.resolve(id: id, decision: decision, appModel: model)
    }, startChatTurn: { text, session in
        do {
            let reply = try await model.engine.faceActs.handle(.send(.init(session: session, text: text, attachments: [],
                expectedSelection: nil, options: .init(hideUserBubble: false))))
            switch reply {
            case .accepted: return nil
            case .committed(let result):
                if let failure = result.publicationFailure {
                    let line = "Your chat is ready, but its shared conversation couldn't be updated. Other surfaces may still open the previous conversation."
                    model.setFailureStatus(line, cause: NativeAgentNotificationActions.notificationError(failure.message))
                    model.systemToasts.push(error: UserFacingError.forAgent(line, cause: failure.message))
                }
                return nil
            case .refused(let issue), .failed(let issue): return issue.message
            default: return "The notification reply was not accepted."
            }
        } catch { return error.localizedDescription }
    })
}
