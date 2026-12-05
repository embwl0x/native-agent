import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import NativeAgentShared
import DeskCore
import SenseCore
import ProviderRouting
import MacNerves
// Blueprint: | `TurnRequest.swift` | Build the held turn with explicit ingress facts |

public struct TurnRequest: Sendable {
    public var message: String
    public var queryUserMessage: String??
    public var sessionID: String?
    public var model: String
    public var reasoningEffort: String
    /// Request restriction; the shared turn owner also applies the saved choice.
    public var fileAccess: String
    public var attachments: [MultimodalAttachment]
    public var persona: String?
    /// The tool-authorization surface. Not provenance: see `origin`.
    public var surface: String
    public var threadKind: ChatThreadKind?
    public var ownedSessionID: String?
    public var careWakes: [CognitiveCareWake]?
    public var suppressUserAppend: Bool

    public var envelope: TurnEnvelope??
    public var verifiedSessionID: String??
    public var verifiedChatID: String??
    public var verifiedUserID: String??
    /// The envelope's delivery route: the turn's trace names the same destination and thread. Outer nil inherits; inner nil clears.
    public var replyRoute: ChatToolSessionContext.ReplyRoute??
    public var origin: ChatMessageOrigin??
    /// Use the enqueued row's run identity so it is not appended twice.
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

    /// The turn this request starts: every ingress fact is a part of it. An
    /// omitted field keeps `parent`'s value, as a nested turn inherits; a
    /// supplied nil clears it. Peer-started input carries steering from its
    /// first line; elevated peers keep only the ordinary floor gates.
    public func turn(dataRoot: URL, id: String = Turn.mintID(), parent: Turn? = nil) -> Turn {
        let run = (pinnedRunID ?? nil) ?? parent?.run ?? UUID().uuidString
        var turn = parent?.derived(id: id, run: run) ?? Turn(dataRoot: dataRoot, id: id, run: run)
        // The request's own session, nil included: nil means resolve one, never the parent's.
        turn.session = sessionID
        if let envelope { turn.envelope = envelope }
        else if turn.envelope == nil {
            turn.envelope = TurnEnvelope(surface: surface, verifiedChatId: verifiedChatID ?? nil,
                verifiedUserId: verifiedUserID ?? nil, deliveryRoute: replyRoute ?? nil)
        }
        if verifiedChatID != nil || verifiedUserID != nil, let envelope = turn.envelope {
            turn.envelope = TurnEnvelope(surface: envelope.surface, agent: envelope.agent,
                verifiedChatId: verifiedChatID ?? envelope.verifiedChatId,
                verifiedUserId: verifiedUserID ?? envelope.verifiedUserId,
                commandSignatureVerified: envelope.commandSignatureVerified, deliveryRoute: envelope.deliveryRoute,
                declaredRemote: envelope.declaredRemote, macContinuation: envelope.macContinuation,
                workIdentity: envelope.workIdentity, answerExperienceID: envelope.answerExperienceID)
        }
        if let replyRoute { turn.envelope = turn.envelope.map { $0.withDeliveryRoute(replyRoute) } }
        // A takeover carried on the envelope is the turn's too: MacControl reads the turn's, the prompt reads the envelope's.
        if turn.macContinuation == nil, let continuation = turn.envelope?.macContinuation { turn.macContinuation = continuation }
        if let verifiedSessionID { turn.verifiedSessionID = verifiedSessionID }
        if let origin { turn.origin = origin }
        turn.rows.threadKind = threadKind
        turn.rows.ownedSessionID = ownedSessionID
        if let codexCompletion { turn.rows.codexCompletion = codexCompletion }
        if let replacementAssistantMessageID { turn.rows.replacementAssistantMessageID = replacementAssistantMessageID }
        if let queryUserMessage { turn.queryUserMessage = queryUserMessage }
        turn.careWakes = careWakes ?? []
        turn.userText = message
        turn.fileAccess = fileAccess
        if let serviceTier { turn.requestedServiceTier = serviceTier }
        turn.peerSteering = steering(over: turn.peerSteering, turn: turn)
        return turn
    }

    /// Recorded steering, including an empty record, is authoritative; an agent's own words steer as that agent.
    private func steering(over inherited: PeerDataTaint?, turn: Turn) -> PeerDataTaint? {
        let dataRoot = turn.dataRoot
        if case .some(.some(let origin)) = origin, let sources = origin.peerSources {
            let taint = inherited ?? PeerDataTaint()
            taint.keep(line: message)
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

    /// Durably append the user row as this request's turn. The row's run is the
    /// request's own pin, never an enclosing turn's.
    public func enqueue(
        on client: SwiftNativeChatOrchestrationClient,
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
        on client: SwiftNativeChatOrchestrationClient,
        parent: Turn? = nil,
        progress: TurnEventSink? = nil
    ) async throws -> ChatResponse {
        try await client.chat(
            message: message,
            sessionId: sessionID,
            model: model,
            reasoningEffort: reasoningEffort,
            fileAccess: fileAccess,
            attachments: attachments,
            persona: persona,
            surface: surface,
            suppressUserAppend: suppressUserAppend,
            progress: progress,
            turn: turn(dataRoot: client.dataRoot, parent: parent),
            serviceTier: serviceTier ?? nil
        )
    }
}

extension TurnRequest {
    public func arrival(_ row: TurnArrival.Row) -> TurnArrival {
        TurnArrival(words: message, attachments: attachments, surface: surface, row: row)
    }
}
