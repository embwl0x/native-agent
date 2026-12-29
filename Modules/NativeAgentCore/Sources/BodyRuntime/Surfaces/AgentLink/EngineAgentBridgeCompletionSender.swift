import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import MacNerves
import ProviderRouting
// Blueprint: | `EngineAgentBridgeCompletionSender.swift` | Deliver bridge completion to local chat, connectors and the phone |

public struct EngineAgentBridgeCompletionSender: AgentBridgeCompletionSending {
  let authorizeTelegramReply: (@Sendable (TelegramConfig, Int) -> Bool)?

  typealias DeliveryError = AgentBridgeCompletionRouter.DeliveryError

  private let engine: @Sendable () throws -> NativeAgentEngine
  private let router: @Sendable () -> AttentionRouter
  let dataRoot: URL
  let silentTelegram: Bool

  public init(engine: @escaping @Sendable () throws -> NativeAgentEngine, router: @escaping @Sendable () -> AttentionRouter,
       dataRoot: URL = PersistenceCore.defaultDataRoot(),
       silentTelegram: Bool = false,
       authorizeTelegramReply: (@Sendable (TelegramConfig, Int) -> Bool)? = nil) {
    self.engine = engine
    self.router = router
    self.dataRoot = dataRoot
    self.silentTelegram = silentTelegram
    self.authorizeTelegramReply = authorizeTelegramReply
  }

  public func refreshLocalChat(sessionId: String?) async {
    await MainActor.run {
      ChatTurnCompleted.post(sessionID: sessionId)
    }
  }

  public func deliverReply(_ response: ChatResponse, deliveryId: String, route: AgentBridgeCompletionRoute,
                    priorVerdict: String?, notifyRequestedResult: Bool) async throws -> AgentBridgeCompletionDelivery {
    if response.isSilentCompletion {
      return AgentBridgeCompletionDelivery(status: "completed", surface: route.surface, delivery: "silence",
        artifactCount: 0, attempts: 0, reason: nil)
    }
    return try await AgentBridgeCompletionRouter.deliverReply(deliveryId: deliveryId, route: route,
      notifyRequestedResult: notifyRequestedResult, recoverTelegram: {
      guard let raw = route.destinationId, let chatID = Int(raw), response.sessionId != nil,
            let config = try TelegramConfig.loadSavedConfiguration(dataRoot: dataRoot), config.enabled,
            authorizeTelegramReply?(config, chatID) != false,
            route.threadId == nil || route.threadId.flatMap(Int.init) != nil,
            let loop = await SenseCore.BackgroundLoopLifetimes.shared.loopRunner(loopId: "telegram_poll") as? TelegramPollLoop,
            loop.dataRoot.standardizedFileURL == dataRoot.standardizedFileURL else {
        throw DeliveryError.invalidTelegramDestination
      }
      return try await loop.recoverReply(response, originRunId: response.runId,
        destination: TelegramDestination(chatId: chatID, threadId: route.threadId.flatMap(Int.init)),
        requesterUserId: route.requesterUserId.flatMap(Int.init), silent: silentTelegram, priorVerdict: priorVerdict)
    }, recoverSlack: {
      guard let loop = await SenseCore.BackgroundLoopLifetimes.shared.loopRunner(loopId: "slack_socket_mode") as? SlackSocketModeLoop,
            loop.dataRoot.standardizedFileURL == dataRoot.standardizedFileURL else {
        throw DeliveryError.missingSlackDestination
      }
      return try await loop.recoverReply(response, originRunId: response.runId, route: route, priorVerdict: priorVerdict)
    }, recoverIOS: {
      guard let sync = try engine().deviceSync else {
        throw PersistenceCoreError.ioFailure("The originating runtime has no phone delivery owner.")
      }
      return try await sync.bridge.recoverReply(response, route: route, priorVerdict: priorVerdict).rawValue
    }, deliverRequestedResult: {
      guard let session = route.turnSessionId ?? response.sessionId else { throw DeliveryError.notificationNotAccepted }
      try await TurnRunner.retainRequestedResult(dataRoot: dataRoot, sessionId: session, runId: response.runId, deliveryId: deliveryId)
      guard try await router().deliverRequestedResult(
        deliveryID: deliveryId, sessionID: session,
        opening: route.turnSessionId == nil ? nil : route.sessionId, dataRoot: dataRoot
      ) else { throw DeliveryError.notificationNotAccepted }
    })
  }

  public func preflight(surface: String, route: AgentBridgeCompletionRoute,
                 artifacts: [AgentBridgeCompletionArtifact]) async throws {
    guard !artifacts.isEmpty else { throw DeliveryError.emptyCompletion }
    for artifact in artifacts {
      try AgentBridgeCompletionRouter.validateAttachmentExpectations(artifact.attachmentExpectations)
    }
    switch route.kind {
    case .telegram:
      guard let config = try TelegramConfig.loadSavedConfiguration(dataRoot: dataRoot), config.enabled, !config.botToken.isEmpty,
            let raw = route.destinationId, let chatID = Int(raw), authorizeTelegramReply?(config, chatID) != false,
            route.threadId == nil || route.threadId.flatMap(Int.init) != nil else { throw DeliveryError.invalidTelegramDestination }
    case .slack: try SlackWebAPI.requireConfiguredToken(dataRoot: dataRoot)
    case .ios:
      guard let key = route.sourceKey, AgentBridgeCompletionRoute.isValidIOSDeviceRouteKey(key) else { throw DeliveryError.missingIOSSourceKey }
    default: break
    }
    if route.kind == .callerResult { _ = try await engine().agents.tasks.callerResultTarget(route) }
  }

  public func send(artifact: AgentBridgeCompletionArtifact, idempotencyKey: String,
            surface: String, route: AgentBridgeCompletionRoute) async -> AgentBridgeTransportResult {
    await AgentBridgeCompletionRouter.sendCallerResult(artifact: artifact, idempotencyKey: idempotencyKey,
      route: route, tasks: { try engine().agents.tasks })
  }
}
