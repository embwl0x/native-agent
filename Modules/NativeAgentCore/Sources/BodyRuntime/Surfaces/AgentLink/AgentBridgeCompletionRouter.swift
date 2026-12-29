import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AgentBridgeCompletionRouter.swift` | `AgentBridgeCompletionRouter`, `validatedRoute`, `deliverAnswer` |

extension AgentBridgeCompletionRoute {
  public init(asking row: AgentConversationRecord, turnSessionId: String) {
    let saved = row.replyRoute ?? [:]
    self.init(surface: saved["surface"] ?? row.sourceSurface, sessionId: row.scopeSessionID,
              destinationId: saved["destinationId"], threadId: saved["threadId"], sourceKey: saved["sourceKey"],
              replyTo: saved["replyTo"], correlationId: saved["correlationId"],
              turnSessionId: turnSessionId == row.scopeSessionID ? nil : turnSessionId,
              requesterUserId: saved["requesterUserId"])
  }

  public var chatToolReplyRoute: ChatToolSessionContext.ReplyRoute {
    ChatToolSessionContext.ReplyRoute(
      surface: surface,
      destinationId: destinationId,
      threadId: threadId,
      sourceKey: sourceKey,
      replyTo: replyTo,
      correlationId: correlationId,
      requesterUserId: requesterUserId
    )
  }
}

public struct AgentBridgeCompletionDelivery: Sendable, Equatable, Codable {
  public let status: String
  public let surface: String
  public let delivery: String
  public let artifactCount: Int
  public let attempts: Int
  public let reason: String?

  public init(status: String, surface: String, delivery: String, artifactCount: Int, attempts: Int, reason: String?) {
    self.status = status; self.surface = surface; self.delivery = delivery
    self.artifactCount = artifactCount; self.attempts = attempts; self.reason = reason
  }
}

public struct AgentBridgeCompletionArtifact: Sendable, Equatable {
  public struct AttachmentExpectation: Sendable, Equatable {
    public let path: String
    public let byteSize: Int
    public let digest: String
  }

  public enum Payload: Sendable, Equatable {
    case text(String)
    case attachment(MultimodalAttachment)
  }

  public let id: String
  public let kind: String
  public let logicalCount: Int
  public let payload: Payload
  public let attachmentExpectations: [AttachmentExpectation]
}

public enum AgentBridgeTransportResult: Sendable, Equatable {
  case accepted
  case alreadyAccepted
  case rejected(reason: String)
  case preDispatchFailed(reason: String)
  case outcomeUnknown(reason: String)
  case settled(AgentBridgeCompletionDelivery)
}

public protocol AgentBridgeCompletionSending: Sendable {
  func deliverReply(_ response: ChatResponse, deliveryId: String, route: AgentBridgeCompletionRoute,
                    priorVerdict: String?, notifyRequestedResult: Bool) async throws -> AgentBridgeCompletionDelivery
  func refreshLocalChat(sessionId: String?) async
  func preflight(
    surface: String,
    route: AgentBridgeCompletionRoute,
    artifacts: [AgentBridgeCompletionArtifact]
  ) async throws
  func send(
    artifact: AgentBridgeCompletionArtifact,
    idempotencyKey: String,
    surface: String,
    route: AgentBridgeCompletionRoute
  ) async -> AgentBridgeTransportResult
}

public enum AgentBridgeCompletionRouter {
  public enum DeliveryError: LocalizedError {
    case invalidTelegramDestination
    case missingSlackDestination
    case missingIOSSourceKey
    case emptyCompletion
    case notificationNotAccepted

    public var errorDescription: String? {
      switch self {
      case .invalidTelegramDestination:
        return "The originating Telegram chat id is missing or invalid."
      case .missingSlackDestination: return "The originating Slack channel id is missing."
      case .missingIOSSourceKey: return "The originating iOS device route key is missing."
      case .emptyCompletion: return "The agent produced no completion text or attachment."
      case .notificationNotAccepted: return "The requested result has not been accepted for phone delivery."
      }
    }
  }

  public static func deliverReply(
    deliveryId: String, route: AgentBridgeCompletionRoute, notifyRequestedResult: Bool,
    recoverTelegram: @Sendable () async throws -> String,
    recoverSlack: @Sendable () async throws -> String,
    recoverIOS: @Sendable () async throws -> String,
    deliverRequestedResult: @Sendable () async throws -> Void
  ) async throws -> AgentBridgeCompletionDelivery {
    let verdict: String
    switch route.kind {
    case .telegram: verdict = try await recoverTelegram()
    case .slack: verdict = try await recoverSlack()
    case .ios: verdict = try await recoverIOS()
    default: throw DeliveryError.emptyCompletion
    }
    var notificationDiagnostic: String? = verdict == "owed" ? "The \(route.surface) delivery journal has no acceptance yet." : nil
    if verdict != "owed", notifyRequestedResult, route.kind?.announcesItself != true {
      do { try await deliverRequestedResult() }
      catch {
        notificationDiagnostic = error.localizedDescription
        nativeLog("Requested result notification remains pending for %@: %@", deliveryId, error.localizedDescription)
      }
    }
    return journalReceipt(verdict, route: route, notificationDiagnostic: notificationDiagnostic)
  }

  static func journalReceipt(_ verdict: String, route: AgentBridgeCompletionRoute,
                             notificationDiagnostic: String? = nil) -> AgentBridgeCompletionDelivery {
    AgentBridgeCompletionDelivery(status: verdict, surface: route.surface, delivery: "route_journal",
      artifactCount: verdict == "owed" ? 0 : 1, attempts: 0,
      reason: verdict == "sent_unconfirmed" ? "Route journal retained an unconfirmed dispatch; automatic resend is disabled." : notificationDiagnostic)
  }

  public static func sendCallerResult(
    artifact: AgentBridgeCompletionArtifact, idempotencyKey: String,
    route: AgentBridgeCompletionRoute, tasks: @Sendable () throws -> AgentContactTasks
  ) async -> AgentBridgeTransportResult {
    do {
      try validateAttachmentExpectations(artifact.attachmentExpectations)
      guard route.kind == .callerResult else { throw DeliveryError.emptyCompletion }
      let part: AgentContactPart
      switch artifact.payload {
      case .text(let text): part = .text(text)
      case .attachment(let attachment):
        part = try AgentContactPart.output(attachment, taskID: "na3.\(route.threadId ?? "").\(route.correlationId ?? "")", here: true)
      }
      return try await tasks().appendCallerResult(part, artifactID: idempotencyKey, route: route)
        ? .accepted : .alreadyAccepted
    } catch { return .rejected(reason: error.localizedDescription) }
  }

  private struct RouteValidationFailure: Error, Equatable {
    let reason: String
  }

  private static func validatedRoute(
    surface: String,
    route: AgentBridgeCompletionRoute
  ) -> Result<AgentBridgeCompletionRoute.Kind, RouteValidationFailure> {
    guard let kind = route.kind else {
      return .failure(RouteValidationFailure(reason: surface.isEmpty
        ? "missing_origin_surface" : "unknown_origin_surface:\(surface)"))
    }
    switch kind {
    case .local: break
    case .callerResult:
      guard let owner = route.destinationId, !owner.isEmpty,
            let context = route.threadId, let request = route.correlationId,
            NativeAgentA2AWire.locator("na3.\(context).\(request)") != nil,
            route.sessionId?.hasPrefix(AgentBridgePrincipal.genericAgentSessionPrefix(owner: owner)) == true else {
        return .failure(RouteValidationFailure(reason: "invalid_caller_result_route"))
      }
    case .telegram:
      guard let destination = route.destinationId, Int(destination) != nil else {
        return .failure(RouteValidationFailure(reason: "invalid_telegram_destination"))
      }
    case .slack:
      guard let destination = route.destinationId?
        .trimmingCharacters(in: .whitespacesAndNewlines),
        !destination.isEmpty else {
        return .failure(RouteValidationFailure(reason: "missing_slack_destination"))
      }
    case .ios:
      guard let sourceKey = route.sourceKey?
        .trimmingCharacters(in: .whitespacesAndNewlines),
        !sourceKey.isEmpty else {
          return .failure(RouteValidationFailure(reason: "missing_ios_source_key"))
      }
      guard AgentBridgeCompletionRoute.isValidIOSDeviceRouteKey(sourceKey) else {
        return .failure(RouteValidationFailure(reason: "invalid_ios_source_key"))
      }
    }
    return .success(kind)
  }


  public static func deliverAnswer(
    turn: Turn,
    deliveryId: String,
    requestDigest: String,
    text: String,
    attachments: [MultimodalAttachment],
    route: AgentBridgeCompletionRoute,
    client: TurnRunner,
    sender: any AgentBridgeCompletionSending,
    lifecycle: ReplyCompletionLedger,
    notifyRequestedResult: Bool = true
  ) async -> AgentBridgeCompletionDelivery {
    return await deliver(turn: turn, deliveryId: deliveryId, requestDigest: requestDigest, text: text, attachments: attachments,
                         route: route, sender: sender, lifecycle: lifecycle, notifyRequestedResult: notifyRequestedResult,
                         askingChatClient: client)
  }

  public static func deliver(
    turn: Turn,
    deliveryId: String,
    requestDigest: String,
    text: String,
    attachments: [MultimodalAttachment],
    route: AgentBridgeCompletionRoute,
    sender: any AgentBridgeCompletionSending,
    lifecycle: ReplyCompletionLedger,
    notifyRequestedResult: Bool = true,
    askingChatClient: (TurnRunner)? = nil
  ) async -> AgentBridgeCompletionDelivery {
    let surface = route.surface.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let notifyRequestedResult = notifyRequestedResult && WorkConversation.handle(route.sessionId) == nil
    let admission: (response: ChatResponse?, priorVerdict: String?, letGo: AgentBridgeCompletionDelivery?)
    do {
      admission = try await lifecycle.deliveryAdmission(deliveryId: deliveryId, requestDigest: requestDigest)
      if let letGo = admission.letGo { return letGo }
    } catch {
      return lifecycleUnavailable(surface: surface, delivery: "none", reason: error.localizedDescription)
    }
    if let response = admission.response, response.isSilentCompletion || route.completedReportOnly == true && !response.hasCompletedReport {
      return await deliverSilence(surface: surface, deliveryId: deliveryId, requestDigest: requestDigest, lifecycle: lifecycle)
    }
    let validatedRoute = Self.validatedRoute(surface: surface, route: route)
    let delivery: String
    switch validatedRoute {
    case .success(.telegram):
      delivery = "telegram"
    case .success(.slack):
      delivery = "slack"
    case .success(.ios):
      delivery = "icloud_and_apns"
    case .success(.local):
      delivery = notifyRequestedResult ? "requested_result_phone" : "local_session_refresh"
    case .success(.callerResult):
      delivery = "retained_caller_result"
    case .failure:
      delivery = "none"
    }

    if case .failure(let failure) = validatedRoute {
      return await recordInvalidRoute(failure, surface: surface, delivery: delivery, deliveryId: deliveryId,
                                      requestDigest: requestDigest, lifecycle: lifecycle)
    }

    if route.turnSessionId != nil, surface == "chat" || validatedRoute == .success(.ios) {
      do {
        guard let askingChatClient, let asking = route.sessionId, !asking.isEmpty,
              let source = route.turnSessionId, let response = admission.response, source == response.sessionId else {
          throw PersistenceCoreError.ioFailure("The saved answer has no matching asking conversation.")
        }
        let person = try SessionConversation.checkedKind(asking, dataRoot: turn.dataRoot)?.isPersonConversation == true
        if validatedRoute == .success(.ios), WorkConversation.handle(route.turnSessionId) != nil, !person {
          throw PersistenceCoreError.ioFailure("The asking conversation is no longer available.")
        }
        let speech = person ? turn[ChatTurnSteering.Speech.self] ?? ChatTurnSteering.Speech(into: asking, from: turn) : nil
        defer { speech?.leave() }
        try await speech?.enter()
        let original = try await SessionHistoryReader(dataRoot: turn.dataRoot).standing(source)
        let answer = original.value?.replay.messages.last {
          $0.role == "assistant" && !$0.replayShape.isTool && $0.savedRunID == response.runId
            && ($0.facts["codexCompletion"] == nil || $0.facts["codexCompletion"]?.objectValue?["deliveryId"] == .string(deliveryId))
        }
        try await askingChatClient.appendAnswerForAskingChat(sessionID: asking, text: text, attachments: attachments,
                                                            surface: surface, deliveryID: deliveryId, original: answer, turn: turn)
      } catch {
        let detail = NativeAppSecretRedactor.redactedRemoteErrorDetail(error.localizedDescription)
        return await recordInvalidRoute(RouteValidationFailure(reason: "I couldn't save the answer in the asking chat. " + detail),
          surface: surface, delivery: "asking_chat_row", deliveryId: deliveryId, requestDigest: requestDigest, lifecycle: lifecycle)
      }
    }
    if validatedRoute != .success(.callerResult) {
      await sender.refreshLocalChat(sessionId: route.sessionId)
    }
    if validatedRoute == .success(.local) {
      return await deliverLocally(response: admission.response, surface: surface, delivery: delivery, deliveryId: deliveryId,
                                  requestDigest: requestDigest, text: text, attachments: attachments, route: route,
                                  lifecycle: lifecycle, notifyRequestedResult: notifyRequestedResult)
    }
    if [.success(.telegram), .success(.slack), .success(.ios)].contains(validatedRoute) {
      return await deliverThroughRoute(surface: surface, deliveryId: deliveryId,
                                       requestDigest: requestDigest, text: text, attachments: attachments, route: route,
                                       sender: sender, lifecycle: lifecycle, notifyRequestedResult: notifyRequestedResult)
    }
    return await deliverCallerArtifacts(surface: surface, delivery: delivery, deliveryId: deliveryId, requestDigest: requestDigest,
                                        text: text, attachments: attachments, route: route, sender: sender, lifecycle: lifecycle)
  }

  private static func deliverSilence(surface: String, deliveryId: String, requestDigest: String,
                                     lifecycle: ReplyCompletionLedger) async -> AgentBridgeCompletionDelivery {
    let result = AgentBridgeCompletionDelivery(status: "completed", surface: surface, delivery: "silence",
      artifactCount: 0, attempts: 0, reason: nil)
    do {
      try await lifecycle.recordDelivery(result, deliveryId: deliveryId, requestDigest: requestDigest)
      return result
    } catch {
      return lifecycleUnavailable(surface: surface, delivery: "silence", reason: error.localizedDescription)
    }
  }

  private static func recordInvalidRoute(_ failure: RouteValidationFailure, surface: String, delivery: String,
                                         deliveryId: String, requestDigest: String,
                                         lifecycle: ReplyCompletionLedger) async -> AgentBridgeCompletionDelivery {
    let result = AgentBridgeCompletionDelivery(
      status: "failed_pre_dispatch",
      surface: surface.isEmpty ? "unknown" : surface,
      delivery: delivery,
      artifactCount: 0,
      attempts: 0,
      reason: failure.reason
    )
    do {
      try await lifecycle.recordDelivery(
        result, deliveryId: deliveryId, requestDigest: requestDigest
      )
      return result
    } catch {
      return lifecycleUnavailable(
        surface: result.surface,
        delivery: delivery,
        reason: "invalid_route_receipt_unavailable:\(error.localizedDescription)"
      )
    }
  }

  private static func deliverLocally(response: ChatResponse?, surface: String, delivery: String, deliveryId: String,
                                     requestDigest: String, text: String, attachments: [MultimodalAttachment],
                                     route: AgentBridgeCompletionRoute, lifecycle: ReplyCompletionLedger,
                                     notifyRequestedResult: Bool) async -> AgentBridgeCompletionDelivery {
    if notifyRequestedResult {
      do {
        guard let response,
              let session = (surface == "chat" ? route.sessionId : route.turnSessionId) ?? response.sessionId else { throw ReplyCompletionLedger.LifecycleError.responseMissing }
        try await TurnRunner.retainRequestedResult(dataRoot: lifecycle.dataRoot,
          sessionId: session, runId: response.runId, deliveryId: deliveryId)
      } catch {
        return lifecycleUnavailable(surface: surface, delivery: delivery,
          reason: "requested_result_intent_not_durable:\(error.localizedDescription)")
      }
    }
    let result = AgentBridgeCompletionDelivery(status: "completed", surface: surface, delivery: delivery,
      artifactCount: text.isEmpty ? attachments.count : attachments.count + 1, attempts: 0, reason: nil)
    do {
      try await lifecycle.recordDelivery(result, deliveryId: deliveryId, requestDigest: requestDigest)
      return result
    } catch {
      return lifecycleUnavailable(surface: surface, delivery: delivery,
        reason: "local_settlement_not_durable:\(error.localizedDescription)")
    }
  }

  private static func deliverThroughRoute(surface: String, deliveryId: String, requestDigest: String, text: String,
                                           attachments: [MultimodalAttachment], route: AgentBridgeCompletionRoute,
                                           sender: any AgentBridgeCompletionSending, lifecycle: ReplyCompletionLedger,
                                           notifyRequestedResult: Bool) async -> AgentBridgeCompletionDelivery {
    let result: AgentBridgeCompletionDelivery
    do {
      let admission = try await lifecycle.deliveryAdmission(deliveryId: deliveryId, requestDigest: requestDigest)
      if let letGo = admission.letGo { return letGo }
      guard var response = admission.response else {
        throw ReplyCompletionLedger.LifecycleError.responseMissing
      }
      response.output = text
      response.attachments = attachments
      result = try await sender.deliverReply(response, deliveryId: deliveryId, route: route,
        priorVerdict: admission.priorVerdict, notifyRequestedResult: notifyRequestedResult)
    } catch {
      result = AgentBridgeCompletionDelivery(status: "owed", surface: surface, delivery: "route_journal",
        artifactCount: 0, attempts: 0, reason: NativeAppSecretRedactor.redactedRemoteErrorDetail(error.localizedDescription))
    }
    do {
      try await lifecycle.recordDelivery(result, deliveryId: deliveryId, requestDigest: requestDigest)
      return result
    } catch {
      return lifecycleUnavailable(surface: surface, delivery: result.delivery,
        reason: [result.reason, error.localizedDescription].compactMap { $0 }.joined(separator: " "))
    }
  }

  private static func deliverCallerArtifacts(surface: String, delivery: String, deliveryId: String, requestDigest: String,
                                              text: String, attachments: [MultimodalAttachment],
                                              route: AgentBridgeCompletionRoute, sender: any AgentBridgeCompletionSending,
                                              lifecycle: ReplyCompletionLedger) async -> AgentBridgeCompletionDelivery {
    func failPreDispatch(reason: String, unavailable: String) async -> AgentBridgeCompletionDelivery {
      let result = AgentBridgeCompletionDelivery(status: "failed_pre_dispatch", surface: surface, delivery: delivery,
        artifactCount: 0, attempts: 0, reason: reason)
      do {
        try await lifecycle.recordDelivery(result, deliveryId: deliveryId, requestDigest: requestDigest)
        return result
      } catch {
        return lifecycleUnavailable(surface: surface, delivery: delivery, reason: "\(unavailable):\(error.localizedDescription)")
      }
    }

    let artifacts: [AgentBridgeCompletionArtifact]
    do {
      artifacts = try Self.artifacts(
        deliveryId: deliveryId,
        text: text,
        attachments: attachments
      )
    } catch {
      return await failPreDispatch(reason: "attachment_validation_failed:\(error.localizedDescription)",
                                   unavailable: "attachment_failure_receipt_unavailable")
    }
    guard !artifacts.isEmpty else {
      return await failPreDispatch(reason: "completion_has_no_deliverable_artifacts",
                                   unavailable: "empty_delivery_receipt_unavailable")
    }

    var acceptedCount = 0
    var attempts = 0
    var status = "completed"
    var failure: String?
    artifactLoop: for artifact in artifacts {
      let verdict: AgentBridgeTransportResult
      do {
        verdict = try await lifecycle.admitCallerResult(deliveryId: deliveryId,
          requestDigest: requestDigest, artifact: artifact) {
          do { try await sender.preflight(surface: surface, route: route, artifacts: [artifact]) }
          catch { return .preDispatchFailed(reason: String(describing: error)) }
          guard !Task.isCancelled else { return .preDispatchFailed(reason: "completion_delivery_cancelled") }
          return await sender.send(artifact: artifact,
            idempotencyKey: stableUUID("\(deliveryId):\(artifact.id)"), surface: surface, route: route)
        }
      } catch {
        return lifecycleUnavailable(surface: surface, delivery: delivery, acceptedCount: acceptedCount,
          attempts: attempts, reason: "\(artifact.kind):delivery_admission_failed:\(error)")
      }
      switch verdict {
      case .settled(let delivery):
        return delivery
      case .accepted:
        attempts += 1
        acceptedCount += artifact.logicalCount
      case .alreadyAccepted:
        acceptedCount += artifact.logicalCount
      case .rejected(let reason):
        attempts += 1
        status = "rejected"
        failure = "\(artifact.kind):\(reason)"
        break artifactLoop
      case .preDispatchFailed(let reason):
        status = "failed_pre_dispatch"
        failure = "\(artifact.kind):\(reason)"
        break artifactLoop
      case .outcomeUnknown(let reason):
        status = "outcome_unknown"
        failure = "\(artifact.kind):\(reason)"
        break artifactLoop
      }
    }

    let result = AgentBridgeCompletionDelivery(
      status: status,
      surface: surface,
      delivery: delivery,
      artifactCount: acceptedCount,
      attempts: attempts,
      reason: failure
    )
    do {
      try await lifecycle.recordDelivery(
        result, deliveryId: deliveryId, requestDigest: requestDigest
      )
      return result
    } catch {
      return lifecycleUnavailable(
        surface: surface,
        delivery: delivery,
        acceptedCount: acceptedCount,
        attempts: attempts,
        reason: "delivery_settlement_not_durable:\(error.localizedDescription)"
      )
    }
  }

  private enum ArtifactBuildError: LocalizedError {
    case unsupportedAttachment
    case missingAttachment
    case attachmentSizeMismatch
    case attachmentDigestMismatch

    var errorDescription: String? {
      switch self {
      case .unsupportedAttachment: return "Completion attachment is not an image artifact."
      case .missingAttachment: return "Completion attachment file is missing or unreadable."
      case .attachmentSizeMismatch: return "Completion attachment byte count changed."
      case .attachmentDigestMismatch: return "Completion attachment content changed."
      }
    }
  }

  public static func artifacts(
    deliveryId: String,
    text: String,
    attachments: [MultimodalAttachment]
  ) throws -> [AgentBridgeCompletionArtifact] {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let validated = try attachments.map { attachment -> (
      MultimodalAttachment,
      AgentBridgeCompletionArtifact.AttachmentExpectation
    ) in
      guard attachment.type.lowercased() == "image",
            attachment.mime.lowercased().hasPrefix("image/") else {
        throw ArtifactBuildError.unsupportedAttachment
      }
      guard let rawPath = attachment.path, !rawPath.isEmpty,
            let data = try? Data(contentsOf: URL(fileURLWithPath: rawPath)),
            !data.isEmpty else {
        throw ArtifactBuildError.missingAttachment
      }
      guard attachment.byteSize == data.count else {
        throw ArtifactBuildError.attachmentSizeMismatch
      }
      return (attachment, .init(
        path: rawPath,
        byteSize: data.count,
        digest: SHA256Hex.of(data)
      ))
    }
    var result: [AgentBridgeCompletionArtifact] = []
    if !trimmed.isEmpty {
      result.append(AgentBridgeCompletionArtifact(
        id: "\(deliveryId):text",
        kind: "text",
        logicalCount: 1,
        payload: .text(trimmed),
        attachmentExpectations: []
      ))
    }
    for (index, item) in validated.enumerated() {
      result.append(AgentBridgeCompletionArtifact(
        id: "\(deliveryId):attachment:\(index):\(item.0.id):\(item.1.digest)",
        kind: "attachment",
        logicalCount: 1,
        payload: .attachment(item.0),
        attachmentExpectations: [item.1]
      ))
    }
    return result
  }

  public static func validateAttachmentExpectations(
    _ expectations: [AgentBridgeCompletionArtifact.AttachmentExpectation]
  ) throws {
    for expectation in expectations {
      guard let data = try? Data(contentsOf: URL(fileURLWithPath: expectation.path)),
            !data.isEmpty else { throw ArtifactBuildError.missingAttachment }
      guard data.count == expectation.byteSize else {
        throw ArtifactBuildError.attachmentSizeMismatch
      }
      guard SHA256Hex.of(data) == expectation.digest else {
        throw ArtifactBuildError.attachmentDigestMismatch
      }
    }
  }

  private static func lifecycleUnavailable(
    surface: String,
    delivery: String,
    acceptedCount: Int = 0,
    attempts: Int = 0,
    reason: String
  ) -> AgentBridgeCompletionDelivery {
    AgentBridgeCompletionDelivery(
      status: "lifecycle_unavailable",
      surface: surface,
      delivery: delivery,
      artifactCount: acceptedCount,
      attempts: attempts,
      reason: reason
    )
  }

  public static func stableUUID(_ value: String) -> String {
    StableHash.sha256UUID(utf8: value).uuidString.lowercased()
  }
}
