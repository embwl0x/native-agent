import SenseCore
import MacNerves
import MindCore
import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `DoorPipeline+Judgment.swift` | Trust judgments, replay identity and the owner of a decision |

extension DoorPipeline {
    static func peerQuote(_ text: String) -> String {
        let quote = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        let said = TurnSecretRedactor.redactText(quote).trimmingCharacters(in: .whitespaces)
        return said.count > 240 ? String(said.prefix(240)) + "…" : said
    }

    func personsAsk(tool: String, input: [String: JSONValue], turn: Turn) async -> String? {
        guard tool == "app", input["preview"] != .bool(true), !StandingBotContinuity.isHelperTurn(turn: turn),
              let ask = turn.personsAsk else { return nil }
        return await ask()?.words
    }

    static func ownersDetail(_ result: JSONValue) -> String? {
        guard case .object(let fields) = result else { return nil }
        return [fields, fields["result"]?.objectValue ?? [:]].lazy.compactMap { $0["detail"]?.stringValue }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    static func withoutBecause(_ call: [String: JSONValue]) -> [String: JSONValue] {
        var call = call
        call["because"] = nil
        call["say"] = nil
        if case .object(var args)? = call["args"] { args["because"] = nil; call["args"] = .object(args) }
        if case .array(let steps)? = call["actions"] { call["actions"] = .array(steps.map { .object(withoutBecause($0.objectValue ?? [:])) }) }
        return call
    }

    func settleCards(decidedBy words: String, tool: String, input: [String: JSONValue], turn: Turn) async -> JSONValue {
        guard let session = turn.verifiedSessionID ?? policy.verifiedSessionId else { return .null }
        let call = Self.withoutBecause(MacInjectionArgRedaction.redacted(tool: tool, input: input, turn: turn))
        let inbox = ApprovalInbox(root: dataRoot)
        let waiting: [ApprovalRecord]
        do { waiting = try await inbox.list(filter: ApprovalFilter(status: "pending", action: tool)) }
        catch { return .object(["unreadable": .string(error.localizedDescription)]) }
        var settled: [JSONValue] = [], failed: [JSONValue] = []
        for record in waiting {
            guard case .object(let payload) = record.payload, payload["kind"] == .string("chat_tool_approval"),
                  payload["toolName"] == .string(tool), payload["origin"]?.objectValue?["sessionId"] == .string(session),
                  case .object(let filed)? = payload["input"], Self.withoutBecause(filed) == call else { continue }
            do {
                _ = try await inbox.resolve(record.id, decision: .canceled,
                    provenance: .local(decidedBy: ApprovalRecord.usersWordDecider + "“\(words)”"))
                settled.append(.string(record.id))
            } catch {
                failed.append(.object(["id": .string(record.id), "error": .string(error.localizedDescription)]))
            }
        }
        guard !settled.isEmpty || !failed.isEmpty else { return .null }
        return .object(["settled": .array(settled), "not_settled": .array(failed)])
    }

    private static func requiresDesktopInteraction(tool: String, capabilities: CapabilitySet) -> Bool {
        let name = tool.replacingOccurrences(of: ".", with: "_")
        if name.hasPrefix("bot_") || name.hasPrefix("shelf_") { return false }
        return !capabilities.isDisjoint(with: .desktopInteraction)
            || ["browser_open_url", "browser_navigate", "browser_chrome_navigate",
                "browser_chrome_scroll", "mac_activate_app", "app_activate", "speak", "voice_speak", "sound_play"].contains(name)
    }

    struct JudgedCall {
        let tool: String
        let input: [String: JSONValue]
        let surface: String
        let turn: Turn
        let work: ChatTurnWork
        let namedConnect: Bool
        let envelope: SecurityToolEnvelope
        let approvedReplayAuthorizes: Bool
        let injectionReplayApprovalID: String?
        let autonomyDecision: AutonomyDecision
        let securityAsked: Bool
        let decidedRequester: String?
        let trustedBridge: Bool
        let requester: String?
        let peerWorded: Bool
        let card: String?
        var decision: AutonomyDecision
        var admission: SecurityToolEnvelope
        var ownUndo: String?
        var theirs = false
        var wordTurn: Turn?
        var cardsSettled: JSONValue = .null
        var ownerAsked = false
        var groupedArgumentRefusal: JSONValue?

        var objection: SecurityWhy? {
            switch decision {
            case .allow: nil
            case .deny: .standing
            case .requireApproval: ownerAsked ? .yours : securityAsked ? envelope.why : peerWorded ? .peer : .standing
            }
        }
    }

    func argumentRefusal(denied: Bool, tool: String, input: [String: JSONValue], surface: String, turn: Turn,
                                 work: ChatTurnWork) async -> JSONValue? {
        guard work.authoredCall?.tool != tool || AuthoredToolEffects.handOperations.contains(tool) else { return nil }
        let turn = turn.with(\.verifiedSessionID, policy.verifiedSessionId ?? turn.verifiedSessionID)
        guard let refusal = await endpoint.preApprovalRefusal(turn: turn, invocation: policy.scoping(work.invocation),
            tool: tool, input: input, surface: surface) else { return nil }
        if ChatToolOutcome.isWaitingInteraction(refusal) { return denied ? nil : refusal }
        return ChatToolOutcome.refusedBeforeRunning(owner: refusal)
    }

    enum ReplayCheck {
        case refused(JSONValue)
        case checked(approvedReplayAuthorizes: Bool, injectionReplayApprovalID: String?)
    }

    func verifyReplay(tool: String, input: [String: JSONValue], surface: String, turn: Turn,
                              envelope: SecurityToolEnvelope) async throws -> ReplayCheck {
        guard let replay = policy.approvedReplay,
              replay.matches(turn: turn, tool: tool, surface: surface, input: input, verifiedSessionID: policy.verifiedSessionId)
        else { return .checked(approvedReplayAuthorizes: false, injectionReplayApprovalID: nil) }
        if !MacInjectionToolNames.isInjectionTool(tool) {
            let verdict = await approvedReplayVerifier.verifyApprovedReplay(
                approvalID: replay.approvalID,
                tool: tool,
                surface: surface,
                input: input
            )
            guard verdict == .verified else {
                let reason = "approved_replay_evidence_unverified: \(verdict.rawValue) "
                    + "(\(tool) replay claimed approval \(replay.approvalID))"
                    + """
                        . Authority: workflows/approvals/requests.json and effect_spends.json. Inspect this card's execution receipt and the effect \
                        owner's state before any new request; a missing or unreadable spend does not prove nothing ran.
                        """
                await audit(
                    Self.securityEnvelope(envelope, decision: .block, reason: reason, why: .unproven, card: replay.approvalID), turn: turn
                )
                let store = verdict == .spendUnavailable || verdict == .notSpentByExecutor ? "effect_spends.json" : "requests.json"
                let path = dataRoot.appendingPathComponent("workflows/approvals/" + store).path
                let remedy: JSONValue = .object(["kind": .string("inspect"),
                    "instruction": .string("""
                        Inspect approval \(replay.approvalID) in requests.json and effect_spends.json, then reconcile the effect owner's receipt. \
                        This replay did not run; the earlier effect is unknown. Reading these files does not establish the outcome or authorize a \
                        resend.
                        """),
                    "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("files.read"),
                        "args": .object(["path": .string(path)])])])])
                return .refused(.object(["status": .string("failed"), "reason": .string(reason), "effects": .string("unknown"), "remedy": remedy]))
            }
            return .checked(approvedReplayAuthorizes: true, injectionReplayApprovalID: nil)
        }
        let verdict = try await injectionApprovalVerifier.verifyInjectionApproval(approvalID: replay.approvalID,
            tool: tool, surface: surface, input: input, turn: turn)
        guard verdict == .verified else {
            let reason = "injection_replay_evidence_unverified: \(verdict.rawValue) "
                + "(\(tool) replay claimed approval \(replay.approvalID))"
            await audit(Self.securityEnvelope(envelope, decision: .block, reason: reason, why: .unproven, card: replay.approvalID), turn: turn)
            throw AutonomyGateError.toolDenied(reason: reason)
        }
        return .checked(approvedReplayAuthorizes: false, injectionReplayApprovalID: replay.approvalID)
    }

    func decideCall(tool: String, input: [String: JSONValue], surface: String, turn: Turn, work: ChatTurnWork,
                            namedConnect: Bool, envelope: SecurityToolEnvelope, approvedReplayAuthorizes: Bool,
                            injectionReplayApprovalID: String?) throws -> JudgedCall {
        let autonomyLevel = envelope.autonomyLevel
        let fullMacOn = [.admitted, .untrustedOrigin].contains(envelope.fullMacYoloAuthority)
        let autonomyDecision: AutonomyDecision
        switch autonomyLevel {
        case .confirm where approvedReplayAuthorizes: autonomyDecision = .allow
        case .confirm: autonomyDecision = .requireApproval(reason: envelope.autonomyReason ?? "The user decides this one.")
        case .blocked: autonomyDecision = .deny(reason: envelope.autonomyReason ?? "The user's Trust settings don't allow this.")
        case .auto: autonomyDecision = .allow
        }
        var admission = envelope
        let securityAsked: Bool
        var decision: AutonomyDecision
        let botDesktop = StandingBotContinuity.isHelperTurn(turn: turn) && !approvedReplayAuthorizes && injectionReplayApprovalID == nil
            && Self.requiresDesktopInteraction(tool: tool, capabilities: envelope.capabilities)
        if case .deny = autonomyDecision {
            decision = autonomyDecision
            securityAsked = false
        } else if envelope.requiresApproval, !approvedReplayAuthorizes {
            decision = .requireApproval(
                reason: envelope.primaryReason
            )
            securityAsked = true
        } else {
            decision = autonomyDecision
            securityAsked = false
        }
        let peerReasonMayReplace: Bool
        if case .deny = decision { peerReasonMayReplace = false } else { peerReasonMayReplace = true }
        let protectedAction = try PeerTurnEffectPolicy.requiresPeerApproval(tool, input: input, turn: turn)
        var decidedRequester = fullMacOn && protectedAction
            && turn.envelope?.workIdentity?.hasPrefix("carry.") == true ? "Full Mac" : nil
        if botDesktop, fullMacOn, case .allow = decision {
            admission = Self.securityEnvelope(envelope, decision: .allow, reason: "The agent decided for a helper", why: .forHelper)
            decidedRequester = "a helper"
        }
        let peerTurnID = PeerDataTaint.attestedPeerID(turn: turn)
        let taint = turn.peerSteering
        var heldTrust: PeerDataTaint.TrustRead?
        let trust: () -> PeerDataTaint.TrustRead = {
            if let heldTrust { return heldTrust }
            let sources = PeerDataTaintDispatcher.trustSources(turn: turn)
            let read = PeerTrust.read(sources, dataRoot: turn.dataRoot)
            heldTrust = read
            return read
        }
        let trustedBridge = PeerDataTaint.trustedTurn(turn, trust: trust)
        let peerApproval = PeerDataTaintDispatcher.peerApproval(turn: turn, surface: surface,
            protectedAction: protectedAction, trust: trust)
        let requester = peerApproval.requester
        var peerWorded = false
        if !approvedReplayAuthorizes, injectionReplayApprovalID == nil,
           peerReasonMayReplace, requester != nil {
            let sources = taint?.untrustedSources(trust: trust) ?? []
            let named = sources.map { source -> String in
                if source.hasPrefix("peer:") { return trust().doorName(String(source.dropFirst(5))) ?? source }
                return source.contains(" ") ? source : source.prefix(1).uppercased() + source.dropFirst()
            }.joined(separator: ", ")
            if fullMacOn, peerApproval.required {
                decision = .requireApproval(reason: try PeerTurnEffectPolicy.floorReason(
                    tool: tool, input: input, requester: named.isEmpty ? requester ?? "" : named,
                    quote: Self.peerQuote(taint?.lastLine ?? ""), turn: turn))
                peerWorded = true
            } else if let requester, protectedAction {
                if fullMacOn {
                    if case .allow = decision {
                        admission = Self.securityEnvelope(envelope, decision: .allow, reason: "The agent decided for \(requester)",
                                                          why: .forAgent)
                        decidedRequester = requester
                    }
                } else if peerApproval.required {
                    let bridgeName = peerTurnID.flatMap { trust().doorName($0) } ?? ""
                    decision = .requireApproval(reason: PeerTurnEffectPolicy.approvalReason(
                        requester: named.isEmpty ? bridgeName : named))
                    peerWorded = true
                }
            }
        }
        let card: String? = if approvedReplayAuthorizes, let replay = policy.approvedReplay { replay.approvalID }
            else if approvedReplayAuthorizes, case .card(let id)? = turn.personAct?.by { id }
            else { injectionReplayApprovalID }
        if approvedReplayAuthorizes || injectionReplayApprovalID != nil, case .allow = decision {
            admission = Self.securityEnvelope(envelope, decision: .allow,
                reason: "approved replay of \(tool) honours approval \(card ?? "unknown")", why: .yourCard, card: card)
        }
        return JudgedCall(tool: tool, input: input, surface: surface, turn: turn, work: work, namedConnect: namedConnect,
            envelope: envelope, approvedReplayAuthorizes: approvedReplayAuthorizes, injectionReplayApprovalID: injectionReplayApprovalID,
            autonomyDecision: autonomyDecision, securityAsked: securityAsked, decidedRequester: decidedRequester, trustedBridge: trustedBridge,
            requester: requester, peerWorded: peerWorded, card: card, decision: decision, admission: admission)
    }

    func recordWhatItStoodOn(_ judged: inout JudgedCall) async {
        let tool = judged.tool, input = judged.input, turn = judged.turn, steering = turn.peerSteering
        guard turn.doorPreview == nil, case .allow = judged.decision, (try? PermissionLaw.toolClass(tool, input: input, turn: turn)) != .read,
              judged.card != nil || steering?.elevatedSources.isEmpty == false
                && !PermissionLaw.personDecided(tool: tool, input: input, turn: turn) else { return }
        let asked = turn.with(\.peerSteering, steering?.withoutElevation()).with(\.personAct, nil)
        var origin = SecurityOriginContext.currentTurn(
            turn: asked.with(\.verifiedSessionID, policy.verifiedSessionId ?? turn.verifiedSessionID), surface: judged.surface)
        if let signed = origin.replay?.senderSigned { origin.commandSignatureVerified = signed }
        let before = await securityCenter.evaluateTool(tool: tool, input: MacInjectionArgRedaction.redacted(tool: tool, input: input, turn: turn),
            origin: origin, enforceAutonomy: false, turn: asked)
        let objection = before.decision == .block ? before.why
            : (try? decideCall(tool: tool, input: input, surface: judged.surface, turn: asked, work: judged.work, namedConnect: judged.namedConnect,
                               envelope: before, approvedReplayAuthorizes: false, injectionReplayApprovalID: nil))?.objection
        guard let objection else { return }
        judged.admission.overruled = objection
        judged.admission.overruledStanding = objection == .standing ? before.autonomyReason : nil
        guard judged.card == nil, let steering else { return }
        judged.admission.why = .taskApproval
        judged.admission.card = steering.grantingCard(trust: PeerTrust.read(steering.checkpointSources, dataRoot: turn.dataRoot))
    }

    func settleWhoDecides(_ judged: inout JudgedCall) async throws -> JSONValue? {
        let tool = judged.tool, input = judged.input, surface = judged.surface, turn = judged.turn, work = judged.work,
            envelope = judged.envelope, securityAsked = judged.securityAsked, autonomyDecision = judged.autonomyDecision,
            requester = judged.requester
        if case .requireApproval = judged.decision, !securityAsked, requester == nil,
           let words = await AgentMade.undoing(tool: tool, input: input,
               origin: .currentTurn(turn: turn.with(\.verifiedSessionID, policy.verifiedSessionId ?? turn.verifiedSessionID), surface: surface),
               security: envelope, turn: turn, securityCenter: securityCenter, peerRequester: requester) {
            judged.admission = Self.securityEnvelope(envelope, decision: .allow, reason: words, why: .ownUndo, over: judged.objection)
            judged.decision = .allow
            judged.ownUndo = words
        }
        if case .requireApproval = autonomyDecision, !securityAsked, requester == nil,
           try PermissionLaw.lever(tool: tool, input: input, turn: turn)?.asks == true {
            let owns = try await TrustCenter(dataRoot: securityCenter.dataRoot).agentOwnsLevers(turn: turn)
            judged.theirs = !owns
        }
        if case .allow = judged.decision {} else {
            if case .deny(let reason) = judged.decision {
                await audit(Self.securityEnvelope(envelope, decision: .block, reason: reason, why: .standing), turn: turn)
                if let refusal = await argumentRefusal(denied: true, tool: tool, input: input, surface: surface, turn: turn, work: work) { return refusal }
            } else if let refusal = await argumentRefusal(denied: false, tool: tool, input: input, surface: surface, turn: turn, work: work) { return refusal }
        }
        if turn.userInitiatedSend?.claim(tool: tool, input: input, surface: surface) == true {
            let name: String = {
                guard case .string(let agent)? = input["agent"], agent.hasPrefix("peer:") else { return "This contact" }
                return PeerTrust.doorName(String(agent.dropFirst(5)), dataRoot: dataRoot) ?? "This contact"
            }()
            switch judged.decision {
            case .allow: break
            case .requireApproval where envelope.capabilities.isSubset(of: .personInitiatedSendOnly):
                judged.admission = Self.securityEnvelope(envelope, decision: .allow, reason: "user-initiated send from a contact thread",
                                                         why: .yourSend, over: judged.objection)
                judged.decision = .allow
            case .requireApproval:
                await audit(Self.securityEnvelope(envelope, decision: .ask,
                    reason: "user-initiated send needs more than the send", why: .moreThanSend, cardUnavailable: true), turn: turn)
                return UserInitiatedSend.refusal("\(name) runs on this Mac, and your Trust setting asks before starting it. Nothing was sent.")
            case .deny:
                await audit(Self.securityEnvelope(envelope, decision: .block,
                    reason: "user-initiated send refused by Trust", why: .standing), turn: turn)
                return UserInitiatedSend.refusal("Your Trust settings don't allow messaging \(name) right now. Nothing was sent.")
            }
        }
        return nil
    }
}
