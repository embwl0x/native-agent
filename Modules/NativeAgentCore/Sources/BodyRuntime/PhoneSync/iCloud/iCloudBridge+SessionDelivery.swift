import DeskCore
import Foundation
import NativeAgentCore
import SenseCore
// Blueprint: | `iCloudBridge+SessionDelivery.swift` | A turn bound to a phone's route settles its saved answer when it ends; its words reach the phone through the conversation |

extension iCloudBridge {
    public func sessionDelivery(_ context: SessionTurnDelivery.Context) throws -> SessionTurnDelivery.Recipient? {
        guard context.dataRoot.standardizedFileURL == sync.dataRoot.standardizedFileURL,
              let route = context.route, ConversationSurfaceProfile(route.surface).isIOSRemote else { return nil }
        guard let sourceKey = route.sourceKey, AgentBridgeCompletionRoute.isValidIOSDeviceRouteKey(sourceKey) else {
            throw ToolFailureError("The phone reply route names no device; nothing was sent.", argumentPath: "route.sourceKey",
                accepted: "iphone, iphone:<device name>", effects: .none)
        }
        guard let replyTo = route.replyTo else {
            throw ToolFailureError("The phone reply route names no client surface; nothing was sent.", argumentPath: "route.replyTo",
                accepted: ICloudPhoneRoute.clientSurfaces.sorted().joined(separator: ", "), effects: .none)
        }
        let dataRoot = sync.dataRoot
        return .init(progress: { _ in }, finish: { _ in
            do {
                guard let response = try await TurnRunner.savedReply(dataRoot: dataRoot,
                    sessionId: context.sessionID, runId: context.runID) else { return }
                _ = try await self.recoverReply(response, route: AgentBridgeCompletionRoute(surface: "ios",
                    sessionId: context.sessionID, sourceKey: sourceKey, replyTo: replyTo,
                    correlationId: context.runID), liveTurn: true)
            } catch { nativeLog("Phone session reply remains unconfirmed: %@", error.localizedDescription) }
        })
    }
}
