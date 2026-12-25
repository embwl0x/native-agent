import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
import UserNotifications
import AppKit
import SenseCore
// Blueprint: | `NativeAgentNotificationActions.swift` | Native response mapping and mounted dispatch: a pressed notification lands where it points (`destination(in:)`), in the window that is up or in the one it opens, and one whose place is gone says so over the chat; pressing one is how the user comes to know what it told; EngineNotificationActions owns effects |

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

    @concurrent static func noteOpened(_ response: Response) async {
        guard response.action != UNNotificationDismissActionIdentifier, let matter = response.route["itemId"] else { return }
        do { try await ForPerson.at(NativeAgentEngine.live.dataRoot).know(matter, by: .opened) }
        catch { ModuleLog.app("[known] a banner was opened, but that could not be saved: %@", error.localizedDescription) }
    }

    @MainActor
    static func handle(_ response: Response) async {
        guard response.action != UNNotificationDismissActionIdentifier else { return }
        if response.action == UNNotificationDefaultActionIdentifier {
            if let model = ApplicationLifetime.shared.appModel,
               response.renderer != nil || currentTarget(model: model) != nil {
                do {
                    let target = try response.renderer.map { renderer in
                        guard let connection = UUID(uuidString: renderer) else { throw FaceWireError.disconnected }
                        return try BodyFacePresentation.require(connection, model: model)
                    } ?? BodyFacePresentation.current(model: model)
                    try await presentFaceNotification(response, target: target)
                } catch { model.setFailureStatus(error, action: "handle the window's notification") }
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
        guard response.action != UNNotificationDefaultActionIdentifier else { return .success(()) }
        var showingApprovals = false
        do {
            try await runNotificationSettlement(response, model: model) { showingApprovals = true }
            presentNotificationOutcome(showingApprovals: showingApprovals, response: response, failed: false)
            return .success(())
        } catch {
            presentNotificationOutcome(showingApprovals: showingApprovals, response: response, failed: true)
            let message = UserFacingError.message(error, action: "do that from the notification")
            model?.setFailureStatus(message, cause: error)
            model?.systemToasts.push(error: message)
            return .failure(error)
        }
    }

    @MainActor
    private static func openUnattachedNotification(_ response: Response) async {
        do {
            try await ApplicationLifetime.shared.prepare()
            guard let model = ApplicationLifetime.shared.appModel else { throw FaceWireError.disconnected }
            try await AppDelegate.openFaceWindow(destination: await response.landing(in: model))
        } catch is CancellationError {
        } catch { AppDelegate.presentFaceUnavailable(error) }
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
