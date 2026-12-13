import SenseCore
import Foundation
import AppKit
import Combine
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
import ProviderRouting
import OSLog
import Network
// Blueprint: | `iCloudBridge+ReplyDelivery.swift` | Observed acceptance, retained signed recovery and stable control and reply identities. |

extension iCloudBridge {
    func publishOwedOutcomes() async {
        do {
            let pending = try await sync.storage.owedOutcomes(dataRoot: sync.dataRoot)
            if !pending.1.isEmpty { syncStatus = "Retained phone publications are unreadable: " + pending.1.joined(separator: "; ") }
            let candidates = (pending.0 + Array(pendingOutcomePublications.values)).sorted { $0.id < $1.id }
            guard let message = candidates.first(where: { $0.id > outcomePublicationCursor }) ?? candidates.first else { return }
            outcomePublicationCursor = message.id
            _ = try await sendChatMessage(text: message.text, sessionID: message.sessionID,
                correlationID: message.correlationID, metadata: message.metadata,
                attachments: message.attachments ?? [], messageID: message.id, timestamp: message.timestamp)
            if Self.isNoPostPublication(message.metadata) {
                ChatTurnCompleted.post(sessionID: message.sessionID)
            }
        } catch {
            syncStatus = "Phone outcome delivery remains owed: \(error.localizedDescription)"
        }
    }

    nonisolated static func isNoPostPublication(_ metadata: [String: String]?) -> Bool {
        metadata?["kind"] == "final" && metadata?["live"] == "true"
            && (metadata?["silence"] != nil || metadata?["readBy"] != nil)
    }

    nonisolated static func isOutcomePublication(_ metadata: [String: String]?) -> Bool {
        ["steered", "steer_returned"].contains(metadata?["kind"] ?? "")
            || metadata?["kind"] == "notice" && metadata?["steering"] == "true" || isNoPostPublication(metadata)
            || metadata?["uncheckpointedEnding"] == "true"
    }

    nonisolated static func terminalPublicationID(_ requestID: String) -> String {
        "phone-ending-" + MacSyncSnapshotIntegrity.digest(Data(requestID.utf8))
    }

    nonisolated static func isTurnMovement(_ metadata: [String: String]?) -> Bool {
        guard let kind = metadata?["kind"], !isOutcomePublication(metadata) else { return false }
        switch kind {
        case "progress": return metadata?["stage"] != "received"
        case "writing", "text_delta", "notice", "tool_use", "tool_result": return true
        default: return false
        }
    }

    nonisolated static func noPostPublicationID(_ requestID: String) -> String {
        "no-post-" + MacSyncSnapshotIntegrity.digest(Data(requestID.utf8))
    }

    nonisolated static func phoneErrorDetail(_ text: String) -> String {
        String(NativeAppSecretRedactor.redactedRemoteErrorDetail(text).prefix(400))
    }

    func sendTerminalWithoutSavedReply(_ text: String, kind: String, to message: BridgeMessage,
                                       sessionID: String?, route: ICloudPhoneRoute, partial: Bool = false,
                                       notify: Bool = false, errorDetail: String? = nil, needs: String? = nil) async -> Bool {
        let id = Self.terminalPublicationID(message.id)
        var metadata = ["kind": kind, "uncheckpointedEnding": "true", "transport": "icloud", "source": "mac",
                        "replyTo": route.replyTo, "targetSourceKey": route.routeKey]
        if partial { metadata["partialReply"] = "true" }
        if notify && kind == "cancelled" { metadata["notifyCancellation"] = "true" }
        if kind == "error" { metadata["errorDetail"] = Self.phoneErrorDetail(errorDetail ?? text) }
        if let needs { metadata["needs"] = needs }
        let root = sync.dataRoot
        do {
            if let sessionID { try await Self.bindReplySession(message, sessionID: sessionID, dataRoot: root) }
            _ = try await sendChatMessage(text: text, sessionID: sessionID, correlationID: message.id,
                metadata: metadata, messageID: id)
            if notify && kind == "error" {
                await sync.relay.sendICloudReplyPushNotification(text: text, sessionID: sessionID, correlationID: message.id, kind: kind)
            }
            return true
        } catch {
            syncStatus = "Phone outcome delivery remains owed: \(error.localizedDescription)"
            do {
                let intended = BridgeMessage.make(id: id, sender: "mac", text: TurnSecretRedactor.redactText(text),
                    sessionID: sessionID, correlationID: message.id, metadata: metadata.mapValues(TurnSecretRedactor.redactText))
                return try await sync.storage.perform {
                    guard let saved = try Self.retainedPhoneEnding(message.id, route: route, dataRoot: root) else { return false }
                    return try Self.matchesPublicationBody(intended, saved: saved)
                }
            } catch {
                nativeLog("[iCloudBridge] phone ending %@ could not be read: %@", id, error.localizedDescription)
                return false
            }
        }
    }

    nonisolated static func retainedPhoneEnding(_ requestID: String, route: ICloudPhoneRoute, dataRoot: URL) throws -> BridgeMessage? {
        guard let saved = try retainedReplyPublication(id: terminalPublicationID(requestID), correlationID: requestID, dataRoot: dataRoot) else {
            return nil
        }
        let request = try readChat(requestID, dataRoot: dataRoot)
        let kind = saved.metadata?["kind"]
        let sessionID: String?
        if let bound = request.assistantSessionId {
            sessionID = bound
        } else if kind == "cancelled" {
            let named = try ChatCancelFlag.namedSession(dataRoot: dataRoot, runId: requestID)
            if let oldBinding = request.stopRequestedSessionId {
                guard named == oldBinding else { throw DeviceSyncError.conflict }
            }
            sessionID = named
        } else {
            sessionID = nil
        }
        guard kind == "error" || kind == "cancelled", saved.sender == "mac", saved.sessionID == sessionID,
              saved.metadata?["uncheckpointedEnding"] == "true", saved.metadata?["replyTo"] == route.replyTo,
              saved.metadata?["targetSourceKey"] == route.routeKey else { throw DeviceSyncError.conflict }
        _ = try NAChatMessageCodec.encode(saved)
        return saved
    }

    func retainedNoPostState(id: String, correlationID: String) async throws -> String? {
        let root = sync.dataRoot
        return try await sync.storage.perform {
            let bytes: Data
            do { bytes = try Data(contentsOf: Self.chatURL(id, dataRoot: root)) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
            let row = try JSONDecoder().decode(ChatRecord.self, from: bytes)
            let secret = try PairingSecret.requireExistingSecret()
            guard row.msgId == id, row.direction == "mac_to_ios", let message = row.outboundMessage,
                  message.id == id, message.correlationID == correlationID, message.verifySignature(secret: secret),
                  Self.isNoPostPublication(message.metadata) else { throw CocoaError(.fileReadCorruptFile) }
            return row.state
        }
    }

    func noteNoPostDeliveryFailure(messageID: String, cause: String) {
        syncStatus = "The terminal phone reply for \(messageID) is not durably settled: \(cause). Repair its chat transaction; do not replay the turn."
    }

    nonisolated static func isRetainedChatReply(kind: String?, canonicalRun: String?) -> Bool {
        kind == nil || ["reply", "final", "codex_completion"].contains(kind ?? "")
            || canonicalRun != nil && ["rejection", "error", "cancelled", "incomplete"].contains(kind ?? "")
    }

    nonisolated public static func failedReplyClaims(dataRoot: URL, changedPath: URL? = nil) throws -> [(path: URL, at: String)] {
        let directory = dataRoot.appendingPathComponent("icloud/chat_transactions", isDirectory: true)
        if let changedPath, changedPath.deletingLastPathComponent().standardizedFileURL != directory.standardizedFileURL { return [] }
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        if let changedPath, !FileManager.default.fileExists(atPath: changedPath.path) { return [] }
        let paths = try changedPath.map { [$0] } ?? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try paths.filter { $0.pathExtension == "json" }.compactMap { path in
            let record = try JSONDecoder().decode(ChatRecord.self, from: Data(contentsOf: path))
            guard record.state == "failed_before_answer" else { return nil }
            let id = record.msgId
            guard !id.isEmpty, let at = record.updatedAt, record.action == "chat",
                  path.deletingPathExtension().lastPathComponent == MacSyncSnapshotIntegrity.digest(Data(id.utf8)) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return (path: path, at: at)
        }
    }

    public func recoverReply(_ response: ChatResponse, route: AgentBridgeCompletionRoute, priorVerdict: String? = nil,
                             liveTurn: Bool = false, firstPublication: Bool = false) async throws -> ReplyVerdict {
        guard let answerSession = response.sessionId else { throw BridgeError.containerUnavailable }
        guard let sourceKey = route.sourceKey, AgentBridgeCompletionRoute.isValidIOSDeviceRouteKey(sourceKey) else {
            throw ToolFailureError("The phone reply route names no device; nothing was sent.", argumentPath: "route.sourceKey",
                accepted: "iphone, iphone:<device name>", effects: .none)
        }
        guard let replyTo = route.replyTo else {
            throw ToolFailureError("The phone reply route names no client surface; nothing was sent.", argumentPath: "route.replyTo",
                accepted: ICloudPhoneRoute.clientSurfaces.sorted().joined(separator: ", "), effects: .none)
        }
        let session = route.sessionId ?? answerSession
        let liveContinuation = liveTurn || route.correlationId != response.runId
        let correlation = liveContinuation ? response.runId : route.correlationId ?? response.runId
        let transportID = "reply-" + MacSyncSnapshotIntegrity.digest(Data("\(answerSession)\n\(response.runId)".utf8))
        let root = sync.dataRoot
        let reservation = try Self.replyReservation(correlation, session: session, sourceKey: sourceKey, dataRoot: root)
        let receipts = try await Self.replyReceipts(dataRoot: root)
        let matching = Self.matchingReplyReceipts(receipts, correlationID: correlation, runID: response.runId)
        let verdict = Self.replyVerdict(matching: matching)
        if verdict != .completed {
            var metadata = ["transport": "icloud", "source": "mac", "assistantRunId": response.runId, "replyTo": replyTo,
                            "targetSourceKey": sourceKey, "canonicalAnswerRunId": response.runId,
                            "canonicalAnswerSessionId": answerSession]
            if liveContinuation || response.isSilentCompletion { metadata["live"] = "true" }
            switch response.terminalState {
            case .failed:
                metadata["kind"] = "error"
                metadata["errorDetail"] = Self.phoneErrorDetail(response.statusDetail ?? "The reply could not be completed.")
            case .stopped: metadata["kind"] = "cancelled"
            case .waiting, .interrupted:
                metadata["kind"] = "incomplete"
                metadata["status"] = response.statusDetail ?? response.terminalState?.rawValue
            case .completed: metadata["kind"] = "final"
            case nil:
                metadata["kind"] = "incomplete"
                metadata["status"] = "The saved reply has no terminal state."
            }
            if response.terminalState != .completed, !response.output.isEmpty { metadata["partialReply"] = "true" }
            if let run = reservation.resendRunId { metadata["canonicalAnswerRunId"] = run }
            if let session = reservation.resendSessionId { metadata["canonicalAnswerSessionId"] = session }
            if let priorVerdict {
                guard priorVerdict == ReplyVerdict.completed.rawValue else { return .owed }
                let attachments = try ICloudIncomingTurnForwarder.bridgeAttachments(from: response.attachments ?? [],
                    text: response.output, sessionID: session, correlationID: correlation, metadata: metadata)
                let secret = try PairingSecret.loadOrGenerateSecret()
                let message = try BridgeMessage.make(id: transportID, sender: "mac", text: response.output,
                    sessionID: session, correlationID: correlation, metadata: metadata, attachments: attachments).signed(with: secret)
                guard await Self.appendChatDeliveryReceipt(message, direction: "mac_to_ios", transport: "legacy_completion",
                    status: .acceptedByTransport,
                    secret: secret, dataRoot: root) else { throw CocoaError(.fileWriteUnknown) }
            } else {
                do {
                    let legacyIDs = Set(matching.compactMap { $0.fields["messageId"]?.stringValue })
                    guard reservation.replyPublicationId != nil || legacyIDs.count <= 1 else { throw DeviceSyncError.conflict }
                    let id = reservation.replyPublicationId ?? legacyIDs.first ?? reservation.outboundMessage?.id ?? transportID
                    let lookupLegacy = !firstPublication && reservation.replyPublicationId == nil
                        && legacyIDs.isEmpty && reservation.outboundMessage == nil
                    let runID = response.runId
                    let saved = try await sync.storage.perform {
                        if lookupLegacy {
                            return try Self.unlinkedReplyPublication(correlationID: correlation, runID: runID, dataRoot: root)
                        }
                        return try Self.retainedReplyPublication(id: id, correlationID: correlation, dataRoot: root)
                    }
                    if let saved {
                        guard Self.matchesReplyPublication(saved, correlationID: correlation, runID: runID) else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        guard saved.sessionID == session else { throw DeviceSyncError.conflict }
                        if let target = saved.metadata?["targetSourceKey"], target != sourceKey { throw DeviceSyncError.conflict }
                        _ = try await sendChatMessage(text: saved.text, sessionID: saved.sessionID, correlationID: saved.correlationID,
                            metadata: saved.metadata, attachments: saved.attachments ?? [], messageID: saved.id, timestamp: saved.timestamp)
                    } else {
                        guard reservation.replyPublicationId == nil else { throw CocoaError(.fileReadNoSuchFile) }
                        var text = response.output
                        let attachments: [NativeAgentShared.MultimodalAttachment]
                        do {
                            attachments = try ICloudIncomingTurnForwarder.bridgeAttachments(from: response.attachments ?? [],
                                text: text, sessionID: session, correlationID: correlation, metadata: metadata)
                        } catch where firstPublication {
                            let detail = "NativeAgent couldn't send the reply's attachments to your phone."
                            nativeLog("[iCloudBridge] reply attachments for %@ could not be prepared: %@", correlation, error.localizedDescription)
                            metadata["kind"] = "error"
                            metadata["errorDetail"] = detail
                            if text.isEmpty { text = detail }
                            else { metadata["partialReply"] = "true" }
                            attachments = []
                        }
                        _ = try await sendChatMessage(text: text, sessionID: session, correlationID: correlation,
                            metadata: metadata, attachments: attachments, messageID: transportID)
                    }
                } catch {
                    guard try await Self.replyVerdict(correlationID: correlation, runID: response.runId, dataRoot: root) == .completed else { throw error }
                }
            }
        }
        guard let settled = try await Self.replyVerdict(correlationID: correlation, runID: response.runId, dataRoot: root), settled == .completed else {
            return .owed
        }
        try await Self.settleReply(correlation, session: session, sourceKey: sourceKey, state: settled.rawValue, dataRoot: root)
        try await TurnRunner.settleReplyCheckpoint(dataRoot: root, sessionId: answerSession,
                                                                           runId: response.runId, verdict: "accepted_by_transport")
        return settled
    }

    nonisolated private static func replyReceipts(dataRoot: URL) async throws -> [ChatDeliveryReceipt] {
        let path = chatDeliveryReceiptsURL(dataRoot: dataRoot)
        return try await DurableFiles.withFileLock(path) { try loadChatDeliveryReceiptRows(path: path) }
    }

    nonisolated static func replyVerdict(correlationID: String, runID: String, dataRoot: URL) async throws -> ReplyVerdict? {
        let rows = try await replyReceipts(dataRoot: dataRoot)
        return replyVerdict(rows: rows, correlationID: correlationID, runID: runID)
    }

    nonisolated private static func replyVerdict(rows: [ChatDeliveryReceipt], correlationID: String, runID: String) -> ReplyVerdict? {
        replyVerdict(matching: matchingReplyReceipts(rows, correlationID: correlationID, runID: runID))
    }

    nonisolated private static func matchingReplyReceipts(_ rows: [ChatDeliveryReceipt], correlationID: String,
                                                           runID: String) -> [ChatDeliveryReceipt] {
        rows.filter { receipt in
            let fields = receipt.fields
            return fields["direction"] == .string("mac_to_ios")
                && fields["correlationId"] == .string(correlationID)
                && isRetainedChatReply(kind: fields["kind"]?.stringValue, canonicalRun: fields["canonicalAnswerRunId"]?.stringValue)
                && ((fields["assistantRunId"] ?? fields["correlationId"]) == .string(runID)
                    || fields["kind"] == .string("codex_completion") && fields["assistantRunId"] == .string(correlationID))
        }
    }

    func resendSavedReply(_ message: BridgeMessage, route phone: ICloudPhoneRoute, dataRoot: URL) async -> Bool? {
        guard message.text.trimmingCharacters(in: .whitespacesAndNewlines) == "/retry resend" else { return nil }
        do {
            guard let session = message.sessionID, NativeAgentChatSessionID.normalizedPathComponent(session) == session else {
                guard await sendTerminalWithoutSavedReply("Open a conversation before asking to resend a saved reply.",
                    kind: "error", to: message, sessionID: nil, route: phone) else { return false }
                return await Self.finishChat(message, dataRoot: dataRoot)
            }
            let source = phone.routeKey
            let route = AgentBridgeCompletionRoute(surface: "ios", sessionId: session, sourceKey: source,
                replyTo: phone.replyTo, correlationId: message.id)
            if try await Self.replyVerdict(correlationID: message.id, runID: message.id, dataRoot: dataRoot) == .completed {
                _ = try await recoverReply(ChatResponse(runId: message.id, model: "", output: "", sessionId: session), route: route)
                return true
            }
            let record = try Self.readChat(message.id, dataRoot: dataRoot)
            var originalRun: String?
            var originalSession = session
            if let saved = record.resendSessionId { originalSession = saved }
            if let saved = record.resendRunId { originalRun = saved }
            else {
                let receipts = try await Self.replyReceipts(dataRoot: dataRoot)
                for (receipt, _) in receipts.reversed() {
                    guard receipt["direction"] == .string("mac_to_ios"),
                          Self.isRetainedChatReply(kind: receipt["kind"]?.stringValue, canonicalRun: receipt["canonicalAnswerRunId"]?.stringValue),
                          receipt["sessionId"] == .string(session),
                          receipt["targetSourceKey"] == .string(source),
                          case .string(let correlation)? = receipt["correlationId"],
                          case .string(let run) = receipt["assistantRunId"] ?? receipt["correlationId"] ?? .null,
                          Self.replyVerdict(rows: receipts, correlationID: correlation, runID: run) == .sentUnconfirmed else { continue }
                    if case .string(let canonical)? = receipt["canonicalAnswerRunId"] { originalRun = canonical }
                    else { originalRun = run }
                    if case .string(let canonical)? = receipt["canonicalAnswerSessionId"] { originalSession = canonical }
                    break
                }
            }
            var response = ChatResponse(
                runId: message.id,
                model: "",
                output: "There's no saved answer waiting to be delivered.",
                sessionId: session,
                terminalState: .completed)
            if let originalRun, !originalRun.isEmpty {
                guard let saved = try await TurnRunner.savedReply(
                    dataRoot: dataRoot,
                    sessionId: originalSession,
                    runId: originalRun) else { return false }
                response = saved
                response.runId = message.id
            }
            try await Self.bindReplySession(message, sessionID: session, dataRoot: dataRoot,
                resendRunID: originalRun ?? "", resendSessionID: originalSession)
            return try await recoverReply(response, route: route) != .owed
        } catch { return false }
    }

    public func sendChatMessage(
        text: String,
        sessionID: String? = nil,
        correlationID: String? = nil,
        metadata: [String: String]? = nil,
        attachments: [NativeAgentShared.MultimodalAttachment] = [],
        messageID: String = UUID().uuidString,
        timestamp: Date? = nil,
        bindNotificationPairing: Bool = false
    ) async throws -> BridgeMessage {
        let root = sync.dataRoot
        let finalReply = correlationID != nil && Self.isRetainedChatReply(
            kind: metadata?["kind"], canonicalRun: metadata?["canonicalAnswerRunId"])
        let movement = Self.isTurnMovement(metadata)
        func requireDeliveryAdmission() async throws {
            guard finalReply || movement else { return }
            try await sync.storage.perform {
                guard try CodexCompletionReadout.permitsDelivery(
                    sessionId: metadata?["canonicalAnswerSessionId"] ?? sessionID,
                    runId: metadata?["canonicalAnswerRunId"] ?? metadata?["assistantRunId"] ?? correlationID,
                    configRoot: InstallPaths.current.bridgeConfigRoot(dataRoot: root), dataRoot: root) else {
                    throw CocoaError(.userCancelled)
                }
            }
        }
        try await requireDeliveryAdmission()
        let (secret, signed) = try await sync.storage.perform {
            let values = try JSONValue.fromEncodable(attachments).mapStrings(TurnSecretRedactor.redactText)
            let safeAttachments = try JSONDecoder().decode([NativeAgentShared.MultimodalAttachment].self,
                from: values.serializedData(pretty: false))
            let secret = try PairingSecret.loadOrGenerateSecret()
            var signedMetadata = metadata?.mapValues(TurnSecretRedactor.redactText)
            if bindNotificationPairing {
                signedMetadata?[BridgeMessage.notificationPairingKey] = BridgeMessage.pairingFingerprint(secret)
            }
            let unsigned = BridgeMessage.make(
                id: messageID,
                sender: "mac",
                text: TurnSecretRedactor.redactText(text),
                sessionID: sessionID,
                correlationID: correlationID,
                metadata: signedMetadata,
                attachments: safeAttachments.isEmpty ? nil : safeAttachments,
                timestamp: timestamp ?? Date()
            )
            let signed = try unsigned.signed(with: secret)
            if metadata?["uncheckpointedEnding"] == "true" { _ = try NAChatMessageCodec.encode(signed) }
            return (secret, signed)
        }
        let runID = metadata?["assistantRunId"] ?? correlationID ?? messageID
        let outcomePublication = Self.isOutcomePublication(metadata)
        let inFlightID = finalReply ? runID : outcomePublication ? messageID : nil
        if let inFlightID, !inFlightReplyIDs.insert(inFlightID).inserted { throw BridgeError.containerUnavailable }
        defer { if let inFlightID { inFlightReplyIDs.remove(inFlightID) } }
        let retainedPublication = finalReply || outcomePublication
        if metadata?["uncheckpointedEnding"] == "true", let pending = pendingOutcomePublications[messageID],
           try !Self.matchesPublicationBody(signed, saved: pending) {
            throw DeviceSyncError.conflict
        }
        if outcomePublication, pendingOutcomePublications[messageID] == nil { pendingOutcomePublications[messageID] = signed }
        if finalReply, let correlationID {
            let verdict = try await Self.replyVerdict(correlationID: correlationID, runID: runID, dataRoot: root)
            if verdict == .completed {
                if outcomePublication {
                    let saved = try await Self.retainPublication(pendingOutcomePublications[messageID] ?? signed,
                                                               secret: secret, dataRoot: root)
                    try await Self.completePublication(saved.id, dataRoot: root)
                    pendingOutcomePublications[messageID] = nil
                    return saved
                }
                return signed
            }
            let hasEnvelope = await sync.storage.perform {
                FileManager.default.fileExists(atPath: Self.chatURL(messageID, dataRoot: root).path)
            }
            if verdict != nil, !hasEnvelope {
                throw DeviceSyncSendOutcomeUnknown(
                    message: """
                        The retained reply has no original signed envelope; reconcile its server/phone evidence before resubmission. Its checkpoint remains \
                        owed.
                        """)
            }
        }
        let msg: BridgeMessage
        if retainedPublication {
            msg = try await Self.retainPublication(pendingOutcomePublications[messageID] ?? signed, secret: secret, dataRoot: root)
            if finalReply { try await Self.linkReplyPublication(msg, dataRoot: root) }
            if outcomePublication { pendingOutcomePublications[messageID] = nil }
        }
        else { msg = signed }
        let operation = movement ? nil : (correlationID.map { "chat turn " + $0 } ?? "message " + msg.id)

        guard let ck = deviceTransport else { throw BridgeError.containerUnavailable }
        do {
            do {
                try await requireDeliveryAdmission()
                try await ck.send(msg) {
                    if finalReply {
                        guard await Self.appendChatDeliveryReceipt(msg, direction: "mac_to_ios", transport: "cloudkit",
                            status: .dispatchReserved, secret: secret, dataRoot: root) else { throw CocoaError(.fileWriteUnknown) }
                    }
                }
                await recordSendResult(operation: operation)
            } catch {
                syncStatus = "CloudKit message submission is unconfirmed: \(error.localizedDescription)"
                await recordSendResult(operation: operation, error: error)
                if retainedPublication {
                    guard await Self.appendChatDeliveryReceipt(msg, direction: "mac_to_ios", transport: "cloudkit",
                        status: .submissionUnknown, secret: secret, dataRoot: root,
                        detail: error.localizedDescription) else { throw CocoaError(.fileWriteUnknown) }
                }
                throw error
            }
            do {
                try await settle { @MainActor [self] in
                    try await recordChatDeliveryReceipt(msg, transport: "cloudkit", status: .acceptedByTransport, secret: secret)
                    if retainedPublication { try await Self.completePublication(msg.id, dataRoot: root) }
                    if outcomePublication { pendingOutcomePublications[messageID] = nil }
                    if finalReply, let sessionID, let correlationID,
                       try await Self.replyVerdict(correlationID: correlationID, runID: runID, dataRoot: root) == .completed {
                        try await TurnRunner.settleReplyCheckpoint(dataRoot: root, sessionId: sessionID,
                                                                                           runId: runID, verdict: "accepted_by_transport")
                    }
                }
            } catch {
                throw DeviceSyncSendOutcomeUnknown(message: "CloudKit accepted the message, but local settlement failed: " + error.localizedDescription)
            }
            lastSyncAt = Date()
            syncStatus = "CloudKit accepted message — waiting for iOS"
            if msg.metadata?["notifyCancellation"] == "true", msg.metadata?["kind"] == "cancelled",
               let correlationID = msg.correlationID {
                await sync.relay.sendICloudReplyPushNotification(
                    text: msg.metadata?["partialReply"] == "true" ? msg.text : "NativeAgent cancelled that reply.",
                    sessionID: msg.sessionID, correlationID: correlationID, kind: "cancelled")
            }
            return msg
        }
    }

    func cloudKitActionResponseMessage(_ response: [String: String], correlationID: String, secret: Data) throws -> BridgeMessage {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(response)
        let unsigned = BridgeMessage.make(
            id: "action-response-" + MacSyncSnapshotIntegrity.digest(Data(correlationID.utf8) + bytes),
            sender: "mac",
            text: String(decoding: bytes, as: UTF8.self),
            correlationID: correlationID,
            metadata: ["kind": "icloud_action_response"]
        )
        return try unsigned.signed(with: secret)
    }

    func sendCloudKitActionResponse(
        _ response: [String: String],
        correlationID: String
    ) async throws {
        guard let deviceTransport else {
            throw BridgeError.containerUnavailable
        }
        do {
            let secret = try sync.engine.pairingSecret()
            let signed = try await Self.retainPublication(cloudKitActionResponseMessage(response, correlationID: correlationID, secret: secret),
                secret: secret, dataRoot: sync.dataRoot)
            try await deviceTransport.send(signed)
            await recordSendResult(operation: "action response \(correlationID)")
            guard await Self.appendActionResponseDeliveryReceipt(
                response: response,
                correlationID: correlationID,
                transport: "cloudkit",
                status: .acceptedByTransport,
                dataRoot: PersistenceCore.defaultDataRoot()
            ) else { throw CocoaError(.fileWriteUnknown) }
            try await Self.completePublication(signed.id, dataRoot: sync.dataRoot)
            lastSyncAt = Date()
            syncStatus = "Sent action response via CloudKit"
        } catch {
            syncStatus = "CloudKit action response waiting to resend: \(error.localizedDescription)"
            await recordSendResult(operation: "action response \(correlationID)", error: error)
            throw error
        }
    }

    private func recordChatDeliveryReceipt(
        _ message: BridgeMessage,
        transport: String,
        status: ChatDeliveryReceiptStatus,
        secret: Data,
        direction: String = "mac_to_ios"
    ) async throws {
        guard await Self.appendChatDeliveryReceipt(
            message,
            direction: direction,
            transport: transport,
            status: status,
            secret: secret,
            dataRoot: sync.dataRoot
        ) else {
            syncStatus = "Message accepted; its delivery receipt remains owed in icloud/chat_delivery_receipts.jsonl."
            throw CocoaError(.fileWriteUnknown)
        }
    }

}
