import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
import UserNotifications
import AppKit
import SenseCore
// Blueprint: | `NativeAgentNotificationActions.swift` | Native response mapping and mounted dispatch; EngineNotificationActions owns effects |

extension NativeAgentNotificationActions.Response {
    init(_ response: UNNotificationResponse) {
        let content = response.notification.request.content
        self.init(
            action: response.actionIdentifier, category: content.categoryIdentifier,
            userInfo: content.userInfo,
            text: (response as? UNTextInputNotificationResponse)?.userText,
            title: content.title, body: content.body
        )
    }
}

extension NativeAgentNotificationActions {
    static func register() {
        UNUserNotificationCenter.current().setNotificationCategories(nativeAgentNotificationCategories(
            approvalCategory: approvalCategory, messageCategory: messageCategory,
            approve: approve, deny: deny, reply: reply, replyPlaceholder: "Message"
        ))
    }

    @MainActor
    static func handle(_ response: Response) async {
        guard response.action != UNNotificationDismissActionIdentifier else { return }
        if response.action == UNNotificationDefaultActionIdentifier, response.category != approvalCategory {
            if let model = ApplicationLifetime.shared.appModel,
               response.renderer != nil || currentTarget(model: model) != nil {
                do {
                    let target = try response.renderer.map { renderer in
                        guard let connection = UUID(uuidString: renderer) else { throw FaceWireError.disconnected }
                        return try BodyFacePresentation.require(connection, model: model)
                    } ?? BodyFacePresentation.current(model: model)
                    try await presentFaceNotification(response, target: target)
                } catch { ApplicationLifetime.shared.appModel?.setFailureStatus(error, action: "handle the window's notification") }
                return
            }
            await openUnattachedNotification(response)
            return
        }
        _ = await settle { @MainActor in
            await deliver(response, model: ApplicationLifetime.shared.appModel)
        }
    }

    @MainActor
    static func settleFace(_ response: Response, model: AppModel) async throws {
        guard response.action != UNNotificationDismissActionIdentifier else { return }
        try await settle { @MainActor in try await deliver(response, model: model).get() }
    }

    @MainActor
    private static func currentTarget(model: AppModel) -> BodyFacePresentation? {
        do { return try BodyFacePresentation.current(model: model) }
        catch { return nil }
    }

    @MainActor
    private static func deliver(_ response: Response, model: AppModel?) async -> Result<Void, any Error> {
        if response.action == UNNotificationDefaultActionIdentifier {
            guard response.category == approvalCategory else { return .success(()) }
            _ = ApplicationLifetime.shared.request(.activity(.approvals))
            return .success(())
        }
        var pending: NotificationPresentation?
        do {
            try await runNotificationSettlement(response, model: model) { pending = $0 }
            await presentNotificationOutcome(pending, response: response, failed: false)
            return .success(())
        } catch {
            await presentNotificationOutcome(pending, response: response, failed: true)
            let message = UserFacingError.message(error, action: "do that from the notification")
            model?.setFailureStatus(message, cause: error)
            model?.systemToasts.push(error: message)
            return .failure(error)
        }
    }

    @MainActor
    private static func openUnattachedNotification(_ response: Response) async {
        if let sessionID = response.sessionID {
            await openConversation(sessionID)
        } else if response.category == messageCategory {
            _ = ApplicationLifetime.shared.request(.sidebar(.chat))
        } else if let handle = response.deskHandle {
            _ = ApplicationLifetime.shared.request(.sidebar(.desk))
            ApplicationLifetime.shared.appModel?.pendingDeskHandle = handle
        } else if let pageRoute = response.pageRoute, let destination = FaceDestination(notificationPageRoute: pageRoute) {
            do {
                try await ApplicationLifetime.shared.prepare()
                try await AppDelegate.openFaceWindow(destination: destination)
            } catch { AppDelegate.presentFaceUnavailable(error) }
        }
    }

    @MainActor
    static func openConversation(_ sessionID: String) async {
        var destination = NativeAgentNavigationDestination.sidebar(.chat).faceDestination
        if let appModel = ApplicationLifetime.shared.appModel {
            await appModel.refreshChatSessionIndex()
            if let session = appModel.engine.transcripts.sessions.first(where: { $0.id == sessionID && $0.archived != true }) {
                await appModel.selectChatSession(session)
                destination = FaceDestination(page: "chat", item: nil, session: session.id, message: nil)
            }
        }
        AppDelegate.requestFaceWindowIfInstalled(destination: destination)
    }

    static func notificationError(_ message: String) -> NSError {
        NSError(domain: "NativeAgentNotification", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

@MainActor
enum NativeAgentApprovalNotifications {
    static func observe() async {
        let engine = NativeAgentEngine.live
        let delivery = ApprovalNotificationDelivery(engine: engine)
        for await _ in await ForPerson.at(engine.dataRoot).changes() {
            guard !Task.isCancelled else { return }
            await delivery.refresh(
                writeSnapshots: { Task { await NativeAgentEngine.liveDeviceSync.engine.writeSnapshots() } }
            )
        }
    }
}
