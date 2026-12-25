import AppKit
import BodyRuntime
import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
import UserNotifications
// Blueprint: | `BodyFaceNotifications.swift` | Native notification effects retain their originating renderer and canonical body action owner; `destination(in:)`, the one place a notification points at: a request where it stands in a conversation, else among the approvals, the conversation and the very message it announced, a Desk item, a page or a card's transcript row; a reply is `BannerReplies`' |

extension NativeAgentNotificationActions.Response {
    init(_ response: NotificationResponse) {
        self.init(action: response.action, category: response.category, userInfo: response.route, text: response.text,
                  title: response.title, body: response.body)
    }

    @MainActor
    func destination(in engine: NativeAgentEngine) async throws -> FaceDestination {
        if category == NativeAgentNotificationActions.approvalCategory {
            if let approvalID, let place = try await engine.cardPlace(approvalID) {
                return .init(page: "chat", item: nil, session: place.session, message: place.row)
            }
            return .init(page: "approvals", item: nil, session: nil, message: nil)
        }
        if let session = sessionID {
            guard let kept = try await engine.transcripts.readSessionIdentity(session), kept.archived != true else {
                throw PartCallError(code: "conversation_unavailable", message: "The conversation this notification came from is archived or gone.")
            }
            return .init(page: "chat", item: nil, session: session, message: route[NativeAgentNotificationRoute.messageKey])
        }
        if let handle = deskHandle { return .init(page: "desk", item: handle, session: nil, message: nil) }
        if let pageRoute {
            guard let page = FaceDestination(notificationPageRoute: pageRoute) else {
                throw PartCallError(code: "page_unavailable", message: "The page this notification points at is not one I have.")
            }
            return page
        }
        guard let card = route[NativeAgentNotificationRoute.cardKey] else {
            return .init(page: "chat", item: nil, session: nil, message: nil)
        }
        guard let raised = try await ForPerson.at(engine.dataRoot).matter("interaction:" + card)?.evidence
            .first(where: { $0.source.hasPrefix(Matter.conversations) }) else {
            throw PartCallError(code: "card_unavailable", message: "This card is no longer kept, so it has no conversation to open.")
        }
        let session = String(raised.source.dropFirst(Matter.conversations.count))
        let row = try await engine.interactions.checkedInteractionsByRow(sessionID: session).get().first { $0.interaction.id == card }?.rowID
        return .init(page: "chat", item: nil, session: session, message: row)
    }

    @MainActor
    func landing(in model: AppModel) async -> FaceDestination {
        do { return try await destination(in: model.engine) } catch {
            let message = UserFacingError.message(error, action: "open what the notification was about")
            model.setFailureStatus(message, cause: error)
            model.systemToasts.push(error: message)
            return .init(page: "chat", item: nil, session: nil, message: nil)
        }
    }
}

@MainActor
func handleFaceNotification(_ response: NotificationResponse, model: AppModel) async throws {
    guard response.action != UNNotificationDismissActionIdentifier else { return }
    let native = NativeAgentNotificationActions.Response(response)
    if response.action == UNNotificationDefaultActionIdentifier {
        try await presentFaceNotification(native, target: try BodyFacePresentation.current(model: model))
        return
    }
    try await NativeAgentNotificationActions.settleFace(native, model: model)
}

@MainActor
func presentFaceNotification(_ native: NativeAgentNotificationActions.Response, target: BodyFacePresentation) async throws {
    try await target.present(.navigate(.init(destination: await native.landing(in: target.model), policy: .foreground)))
}

@MainActor
func presentNotificationOutcome(showingApprovals: Bool, response: NativeAgentNotificationActions.Response, failed: Bool) {
    guard showingApprovals || failed else { return }
    AppDelegate.requestFaceWindowIfInstalled(destination:
        showingApprovals || response.category == NativeAgentNotificationActions.approvalCategory ? .approvals : .chat)
}

@MainActor
func runNotificationSettlement(_ native: NativeAgentNotificationActions.Response, model: AppModel?,
                               showApprovals: () -> Void) async throws {
    guard let model else {
        switch (native.category, native.action) {
        case (NativeAgentNotificationActions.approvalCategory, NativeAgentNotificationActions.approve),
             (NativeAgentNotificationActions.approvalCategory, NativeAgentNotificationActions.deny):
            throw NativeAgentNotificationActions.notificationError("Approvals are not ready. Open NativeAgent to review the request.")
        default:
            return
        }
    }
    try await model.engine.handleNotificationAction(native, showApprovals: showApprovals, resolveApproval: { shown, decision in
        await ApprovalDecisionAction.resolve(shown, decision: decision, appModel: model)
    })
}
