import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import NativeAgentShared
import DeskCore
import SenseCore
import ProviderRouting
// Blueprint: | `TurnRequest.swift` | Build the held turn with explicit ingress facts |

public struct TurnRequest: Sendable {
    public var message: String
    var contactFrame: FramedReply?
    public var queryUserMessage: String??
    public var sessionID: String?
    public var model: String
    public var reasoningEffort: String
    public var fileAccess: String
    public var attachments: [MultimodalAttachment]
    public var persona: String?
    public var surface: String
    var draftRevision: DraftRevision?
    public var threadKind: ChatThreadKind?
    public var ownedSessionID: String?
    public var careWakes: [CognitiveCareWake]?
    public var suppressUserAppend: Bool

    public var envelope: TurnEnvelope??
    public var verifiedSessionID: String??
    public var verifiedChatID: String??
    public var verifiedUserID: String??
    public var replyRoute: ChatToolSessionContext.ReplyRoute??
    public var attribution: MessageAttribution?
    public var origin: ChatMessageOrigin??
    public var pinnedRunID: String??
    public var codexCompletion: CodexCompletionTranscriptBinding??
    public var replacementAssistantMessageID: String??
    public var serviceTier: String??

    public init(
        message: String,
        sessionID: String?,
        model: String = "",
        reasoningEffort: String = "",
        fileAccess: String = "auto",
        attachments: [MultimodalAttachment] = [],
        persona: String? = nil,
        surface: String,
        suppressUserAppend: Bool = false,
        envelope: TurnEnvelope?? = nil,
        verifiedSessionID: String?? = nil,
        verifiedChatID: String?? = nil,
        verifiedUserID: String?? = nil,
        replyRoute: ChatToolSessionContext.ReplyRoute? = nil,
        origin: ChatMessageOrigin?? = nil,
        attribution: MessageAttribution? = nil,
        pinnedRunID: String?? = nil,
        codexCompletion: CodexCompletionTranscriptBinding?? = nil,
        replacementAssistantMessageID: String?? = nil,
        serviceTier: String?? = nil,
        queryUserMessage: String?? = nil,
        threadKind: ChatThreadKind? = nil,
        ownedSessionID: String? = nil,
        careWakes: [CognitiveCareWake]? = nil
    ) {
        self.message = message
        self.careWakes = careWakes
        self.queryUserMessage = queryUserMessage
        self.sessionID = sessionID
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.fileAccess = fileAccess
        self.attachments = attachments
        self.persona = persona
        self.surface = surface
        self.threadKind = threadKind
        self.ownedSessionID = ownedSessionID
        self.suppressUserAppend = suppressUserAppend
        self.envelope = envelope
        self.verifiedSessionID = verifiedSessionID
        self.verifiedChatID = verifiedChatID
        self.verifiedUserID = verifiedUserID
        self.replyRoute = replyRoute.map { Optional($0) }
        self.origin = origin
        self.attribution = attribution
        self.pinnedRunID = pinnedRunID
        self.codexCompletion = codexCompletion
        self.replacementAssistantMessageID = replacementAssistantMessageID
        self.serviceTier = serviceTier
    }

    public func consuming(_ enqueued: EnqueuedUserMessage) -> TurnRequest {
        var turn = self
        turn.sessionID = enqueued.sessionId
        turn.pinnedRunID = enqueued.runId
        turn.suppressUserAppend = true
        return turn
    }

    public func turn(dataRoot: URL, id: String = Turn.mintID(), parent: Turn? = nil) -> Turn {
        let run = (pinnedRunID ?? nil) ?? parent?.run ?? UUID().uuidString
        var turn = parent?.derived(id: id, run: run) ?? Turn(dataRoot: dataRoot, id: id, run: run)
        turn.session = sessionID
        if let envelope { turn.envelope = envelope }
        else if turn.envelope == nil {
            turn.envelope = TurnEnvelope(surface: surface, verifiedChatId: verifiedChatID ?? nil,
                verifiedUserId: verifiedUserID ?? nil, deliveryRoute: replyRoute ?? nil)
        }
        if verifiedChatID != nil || verifiedUserID != nil, let envelope = turn.envelope {
            turn.envelope = envelope.replacing(verifiedChatId: verifiedChatID, verifiedUserId: verifiedUserID)
        }
        if let replyRoute { turn.envelope = turn.envelope.map { $0.withDeliveryRoute(replyRoute) } }
        if let verifiedSessionID { turn.verifiedSessionID = verifiedSessionID }
        if let origin { turn.origin = origin }
        turn.afterTurnOrigin = nil
        turn.messageAttribution = attribution
        if attribution == nil, !suppressUserAppend, (replacementAssistantMessageID ?? nil) == nil {
            if case .some(.some(let source)) = origin, source.agent == "self", source.authored == .agent, source.replyTo == nil {
                turn.messageAttribution = MessageAttribution(.myself, relay: .init(surface: source.surface))
            } else if parent == nil, turn.origin == nil {
                turn.messageAttribution = .direct(turn.envelope, surface: surface)
            } else {
                turn.messageAttribution = MessageAttribution(.unknown, relay: .init(surface: turn.origin?.surface ?? surface), evidence: .unknown)
            }
        }
        turn.rows.threadKind = threadKind
        turn.rows.ownedSessionID = ownedSessionID
        turn.rows.inHand = nil
        turn.rows.heardTo = nil
        turn.rows.viewpoint = nil
        turn.rows.draftRevision = draftRevision
        if let codexCompletion { turn.rows.codexCompletion = codexCompletion }
        if let replacementAssistantMessageID { turn.rows.replacementAssistantMessageID = replacementAssistantMessageID }
        if let queryUserMessage { turn.queryUserMessage = queryUserMessage }
        turn.careWakes = careWakes ?? []
        if let saved = turn.resumingCheckpoint, saved.turnId == id {
            turn[CareNumbers.self] = CareNumbers(saved.careNumbers)
        } else if parent?.id != id || turn[CareNumbers.self] == nil {
            turn[CareNumbers.self] = CareNumbers()
        }
        turn[FramedReply.Held.self] = contactFrame
        turn.userText = message
        turn.fileAccess = fileAccess
        if let serviceTier { turn.requestedServiceTier = serviceTier }
        turn.peerSteering = steering(over: turn.peerSteering, turn: turn)
        return turn
    }

    private func steering(over inherited: PeerDataTaint?, turn: Turn) -> PeerDataTaint? {
        let dataRoot = turn.dataRoot
        if case .some(.some(let origin)) = origin, let sources = origin.peerSources {
            let taint = inherited ?? PeerDataTaint()
            taint.keep(line: contactFrame?.body.value ?? turn.queryUserMessage ?? message)
            for source in sources { taint.mark(dataRoot: dataRoot, peer: source) }
            for source in origin.elevatedPeerSources ?? [] { taint.elevate(dataRoot: dataRoot, peer: source) }
            return taint
        }
        guard case .some(.some(let origin)) = origin, origin.authored == .agent,
              let agent = origin.agent, agent != "self", !agent.hasPrefix("bot:") else { return inherited }
        let taint = inherited ?? PeerDataTaint()
        if agent != "agent" {
            taint.mark(dataRoot: dataRoot, peer: PeerDataTaint.attestedPeerID(turn: turn).map { "peer:" + $0 } ?? agent, line: message)
        } else if PeerTurnEffectPolicy.isPeerBridge(surface: surface) {
            taint.keep(line: message)
        } else {
            taint.mark(dataRoot: dataRoot, peer: PeerDataTaint.attestedPeerID(turn: turn).map { "peer:" + $0 } ?? "a peer", line: message)
        }
        return taint
    }

    public func enqueue(
        on client: TurnRunner,
        parent: Turn? = nil,
        mechanicalRow: CognitiveMechanicalRowKind? = nil,
        awaitingConsumption: Bool = true
    ) async throws -> EnqueuedUserMessage {
        var turn = turn(dataRoot: client.dataRoot, parent: parent)
        turn.run = (pinnedRunID ?? nil) ?? UUID().uuidString
        return try await client.enqueueUserMessage(
            message: message,
            sessionId: sessionID,
            persona: persona,
            surface: surface,
            attachments: attachments,
            mechanicalRow: mechanicalRow,
            awaitingConsumption: awaitingConsumption,
            turn: turn
        )
    }

    public func chat(
        on client: TurnRunner,
        parent: Turn? = nil,
        progress: TurnEventSink? = nil
    ) async throws -> ChatResponse {
        let ingress = turn(dataRoot: client.dataRoot, parent: parent)
        return try await TurnAdmission.withStopRegistration(turn: ingress, sessionID: sessionID) { held in
            try await chat(on: client, holding: held, progress: progress)
        }
    }
}

extension TurnRequest {
    public func arrival(_ row: TurnArrival.Row) -> TurnArrival {
        TurnArrival(words: message, attachments: attachments, surface: surface, row: row)
    }
}
