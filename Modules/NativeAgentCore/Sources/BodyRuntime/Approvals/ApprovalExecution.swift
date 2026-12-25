import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import MindCore
import MacNerves
import DeskCore
// Blueprint: | `ApprovalExecution.swift` | Shared tap or user-message authority; approval execution retains outcomes until receipt settlement |
public struct ApprovalExecution: Sendable {
    let effects: any ApprovalTransactionEffects
    let dataRoot: URL
    let jobStore: AgentJobStore
    public init(effects: any ApprovalTransactionEffects, jobStore: AgentJobStore, dataRootOverride: URL? = nil) {
        self.jobStore = jobStore
        self.effects = effects
        self.dataRoot = dataRootOverride ?? ApprovalInbox.defaultDataRoot()
    }

    @concurrent public static func decisionProvenance(id: String, turn: Turn, dataRoot: URL) async throws -> ApprovalResolutionProvenance {
        if let act = turn.personAct {
            guard let provenance = ApprovalResolutionProvenance(personAct: act) else {
                throw ToolFailureError("This door did not verify who tapped it, so the approval was not answered. "
                    + "Pair the phone or admit the Telegram sender again.", effects: .none,
                    owner: "approval " + id, code: "approval_identity_required")
            }
            return provenance
        }
        let record = try await ApprovalInbox(root: dataRoot).get(id)
        func refuse() -> ToolFailureError {
            ToolFailureError("Deciding an approval is the user's at every posture: \(record.title) waits for the user's tap. "
                + "inbox.withdraw takes back your own ask.", effects: .none, owner: "approval " + id,
                personDecides: true, code: "owners_call", status: .refused)
        }
        guard let envelope = turn.envelope, envelope.agent == nil,
              turn.origin?.agent == nil, turn.origin?.authored != .agent,
              turn.origin?.surface == nil || turn.origin?.surface == envelope.surface,
              let steering = turn.peerSteering, steering.checkpointSources.isEmpty,
              (turn.origin?.peerSources ?? []).isEmpty, (turn.origin?.elevatedPeerSources ?? []).isEmpty,
              turn.rows.hiddenInput == nil, turn.rows.questionRunID == nil,
              let sessionID = turn.session, NativeAgentChatSessionID.normalizedPathComponent(sessionID) == sessionID,
              !sessionID.isEmpty else { throw refuse() }
        let door: ApprovalResolutionProvenance
        switch envelope.surface {
        case "chat":
            guard envelope.declaredRemote == false else { throw refuse() }
            door = .local(decidedBy: "mac_ui")
        case "ios":
            guard envelope.commandSignatureVerified == true, let clientID = envelope.deliveryRoute?.sourceKey,
                  !clientID.isEmpty else { throw refuse() }
            door = .signedIOS(clientID: clientID, decidedBy: "ios_signed_operator")
        case "telegram":
            guard let chatID = envelope.verifiedChatId, let userID = envelope.verifiedUserId,
                  try await SecurityCenter(dataRoot: dataRoot).remoteSenderIsAllowlisted(
                    .currentTurn(turn: turn, surface: envelope.surface)) else { throw refuse() }
            door = .telegram(chatID: chatID, userID: userID)
        default: throw refuse()
        }
        guard record.status == "pending", !record.isAgentsOwnDecision,
              try !PermissionLaw.humanDecides(action: record.action, payload: record.payload, turn: turn) else { throw refuse() }
        let messageID = try await personMessageID(sessionID: sessionID, turn: turn, dataRoot: dataRoot)
        guard let messageID else { throw refuse() }
        guard await ChatTurnSteering.shared.canAttributeToOpeningMessage(sessionId: sessionID, turn: turn, dataRoot: dataRoot) else {
            throw ToolFailureError("The exact message authorizing this decision cannot be established after a message joins a running turn "
                + "or when its open-turn record is unavailable. Nothing was answered. Read the card first or ask the user to tap it; "
                + "you can answer in a fresh message.", effects: .none, owner: "approval " + id,
                personDecides: true, code: "owners_call", status: .refused)
        }
        guard turn.resumingCheckpoint == nil, turn.messageDecisionCalls?.hasOtherCallStarted == false else {
            throw ToolFailureError("This turn started another call, or its earlier calls cannot be verified. "
                + "Read the card first or ask the user to tap it. You can answer in a fresh message.", effects: .none,
                owner: "approval " + id, personDecides: true, code: "owners_call", status: .refused)
        }
        return .userMessage(sessionID: sessionID, messageID: messageID, door: door)
    }

    @concurrent private static func personMessageID(sessionID: String, turn: Turn, dataRoot: URL) async throws -> String? {
        guard let kind = try SessionConversation.checkedKind(sessionID, dataRoot: dataRoot),
              kind == .direct || (turn.envelope?.surface == "telegram" && kind == .channel),
              try !SessionConversation.checkedIsHelper(sessionID, dataRoot: dataRoot) else { return nil }
        let saved = try await StandingTranscripts.saved(at: dataRoot.appendingPathComponent("chat/messages/\(sessionID).jsonl"))
        guard saved.transcript?.replay.missing == nil else {
            throw ToolFailureError("Part of what was saved in this conversation can't be read, so the user's words here cannot be proven to be the "
                + "ones deciding this. Nothing was answered. Ask the user to tap the card.", effects: .none, owner: "chat/messages/\(sessionID).jsonl",
                personDecides: true, code: "owners_call", status: .refused)
        }
        let messages = saved.rows.filter { $0.role == "user" && $0.savedRunID == turn.run }
        guard messages.count == 1, let id = messages[0].savedMessageID,
              case let metadata = messages[0].facts, metadata["mechanicalKind"] == nil,
              case .object(let envelope)? = metadata["envelope"], envelope["agent"] == nil,
              envelope["surface"] == turn.envelope.map({ .string($0.surface) }),
              metadata["untrusted_sources"] == nil || metadata["untrusted_sources"] == .array([]) else { return nil }
        if let origin = metadata["origin"] {
            guard case .object(let fields) = origin, fields["agent"] == nil, fields["authored"] != .string("agent") else { return nil }
        }
        return id
    }

    public func resolveApproval(
        id: String,
        decision: String,
        provenance: ApprovalResolutionProvenance = .local(decidedBy: "mac_ui"),
        turn: Turn
    ) async throws -> ApprovalRecord {
        let inbox = ApprovalInbox(
            root: dataRoot
        )
        let approvalAction = InboxActionVocabulary.ApprovalAction(rawValue: InboxActionVocabulary.normalizedAction(decision))
        let decisionEnum: ApprovalDecision
        switch approvalAction {
        case .some(.approve), .some(.approveTask): decisionEnum = .approved
        case .some(.reject): decisionEnum = .denied
        case nil where decision == "approved": decisionEnum = .approved
        case nil where decision == "denied" || decision == "rejected": decisionEnum = .denied
        case nil where decision == "cancel" || decision == "canceled": decisionEnum = .canceled
        case nil:
            throw NSError(domain: "NativeAgentApprovals", code: 400, userInfo: [
                NSLocalizedDescriptionKey: "unknown decision verb: \(decision)"
            ])
        }
        let rec: ApprovalRecord
        var repairedExecutionReceipt = false
        let existing = try await inbox.get(id)
        if case .userMessage = provenance {
            guard try await Self.decisionProvenance(id: id, turn: turn, dataRoot: dataRoot) == provenance else {
                throw ToolFailureError("The deciding message does not match this turn. Nothing was answered.", effects: .none,
                    owner: "approval " + id, code: "owners_call")
            }
        }
        if existing.action == StudioCanonProposal.approvalAction {
            _ = try StudioCanonProposal.draft(of: existing)
        }
        do {
            rec = try await inbox.resolve(id, decision: decisionEnum, provenance: provenance,
                scope: approvalAction == .approveTask ? "task" : nil, shown: turn.shownRequest)
        } catch let error as ApprovalInboxError {
            guard case .alreadyResolved = error else { throw error }
            let resolved = try await inbox.get(id)
            guard resolved.status == "resolved", resolved.decision == decisionEnum.rawValue,
                  let retained = try ApprovalExecutionOwners.shared.acquireRetained(root: dataRoot, approvalID: id)
            else { throw error }
            rec = try await settleApprovalExecution(id, dataRoot: dataRoot, settlement: retained).get()
            repairedExecutionReceipt = true
        }
        let deciding = turn.execution == nil ? nil
            : ChatToolSessionInjection.currentSession(turn: turn).flatMap(NativeAgentChatSessionID.normalizedPathComponent)
        let replay = Self.chatToolApprovalReplay(from: rec)
        let originSession = replay.flatMap { NativeAgentChatSessionID.normalizedPathComponent($0.sessionId) }
        let reportInBackground = deciding != nil && deciding == originSession
        var domainExecutionRequested = false
        if repairedExecutionReceipt {
            if !rec.action.hasPrefix("connector.action."), !Task.isCancelled {
                await ensureChatToolApprovalOutcomeReceipt(approvalID: rec.id, dataRoot: dataRoot, reportInBackground: reportInBackground)
            }
        } else if let executor = approvalExecutors(turn: turn).first(where: {
            ExecutionEventVocabulary.matches(rec.action, $0.action)
        }) {
            domainExecutionRequested = true
            try await executor.execute(rec)
        } else if let replay {
            await applyResolvedChatToolApproval(from: rec, replay: replay, dataRoot: dataRoot, reportInBackground: reportInBackground)
        } else if rec.action.hasPrefix("connector.action.") {
            _ = await applyResolvedConnectorAction(
                from: rec,
                dataRoot: dataRoot
            )
        }
        if ApprovalExecutionOwners.shared.settlement(root: dataRoot, approvalID: rec.id) != nil {
            throw NSError(domain: "NativeAgentApprovals", code: 500, userInfo: [
                NSLocalizedDescriptionKey: """
                    The execution outcome is retained, but its receipt could not be saved. Retry the same decision before closing the app to save it \
                    without running the action again.
                    """
            ])
        }
        if !Task.isCancelled, replay == nil {
            await ensureChatToolApprovalOutcomeReceipt(approvalID: rec.id, dataRoot: dataRoot)
        }
        let finalRecord = try await inbox.get(rec.id)
        if domainExecutionRequested, finalRecord.executedAction == nil {
            let detail = finalRecord.unfinished ?? "No result has come back yet; it may still run."
            throw NSError(domain: "NativeAgentApprovals", code: 503, userInfo: [
                NSLocalizedDescriptionKey: "Your decision is saved. \(detail)"
            ])
        }
        return finalRecord
    }
}
