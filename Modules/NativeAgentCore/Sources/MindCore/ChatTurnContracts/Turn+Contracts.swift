import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
import Synchronization
// Blueprint: | `Turn+Contracts.swift` | `Turn` holds admission, execution, sinks and sticky message-decision call evidence; `TurnRows` owns rows |

/// Shared by nested executions on the same turn; replacing a model loop cannot erase a started call.
package final class MessageDecisionCalls: Sendable {
    private let otherCallStarted = Atomic(false)
    package var hasOtherCallStarted: Bool { otherCallStarted.load(ordering: .acquiring) }
    package func noteOtherCallStarted() { otherCallStarted.store(true, ordering: .releasing) }
    package init() {}
}

public struct TurnRows: Sendable, Equatable {
    /// Only an explicitly hidden arrival supplies this; a missing transcript row never does.
    public var hiddenInput: TurnCheckpoint.HiddenInput?
    /// What the creating ingress declares its session is; continuations keep the row's kind.
    public var threadKind: ChatThreadKind?
    public var ownedSessionID: String?
    public var replacementAssistantMessageID: String?
    /// The question a regenerate updates in place and history excludes.
    public var replacementUserMessageID: String?
    public var codexCompletion: CodexCompletionTranscriptBinding?
    public var pinnedUserMessageID: String?
    /// A room import keeps its source timestamp.
    public var importedMessageCreatedAt: String?
    /// The run whose user row holds this turn's question when the turn writes none: a card continuation answers its origin's.
    public var questionRunID: String?
    public init() {}
}

private enum EnvelopePart: TurnPart { static let unset: TurnEnvelope? = nil }
private enum UserTextPart: TurnPart { static let unset: String? = nil }
private enum RendersCardsPart: TurnPart { static let unset = false }
private enum SettingEvidencePart: TurnPart {
    static let unset: (@Sendable (String, JSONValue, JSONValue, String) async -> Bool?)? = nil
}
private enum PersonsAskPart: TurnPart { static let unset: (@Sendable () async -> String?)? = nil }
private enum OriginPart: TurnPart { static let unset: ChatMessageOrigin? = nil }
private enum RowsPart: TurnPart { static let unset = TurnRows() }
private enum RuntimePart: TurnPart { static let unset: ChatTurnRuntimeContext.Active? = nil }
private enum ReplyChoicesPart: TurnPart { static let unset: ReplyChoices? = nil }
private enum ExecutionPart: TurnPart { static let unset: ChatTurnExecution? = nil }
private enum PeerSteeringPart: TurnPart { static let unset: PeerDataTaint? = nil }
private enum NoticesPart: TurnPart { static let unset: (@Sendable (String, String) async -> Void)? = nil }
private enum MessageDecisionCallsPart: TurnPart { static let unset: MessageDecisionCalls? = nil }

/// A lexical scope over an explicit value. The closure receives what it holds;
/// no child task or later callback can discover it through ambient state.
public func holding<Value: Sendable, Result>(_ value: Value,
    isolation: isolated (any Actor)? = #isolation,
    operation: (Value) async throws -> Result
) async rethrows -> Result { try await operation(value) }

public func holding<Value, Result>(_ value: Value,
    operation: (Value) throws -> Result
) rethrows -> Result { try operation(value) }

extension Turn {
    package var messageDecisionCalls: MessageDecisionCalls? {
        get { self[MessageDecisionCallsPart.self] }
        set { self[MessageDecisionCallsPart.self] = newValue }
    }
    /// Only a mounted stream on a card-rendering route can withhold the card's prose.
    public var replyIsTextOnly: Bool {
        !(replyStreamRendersCards && (replyRoute?.rendersInlineCards ?? true))
    }
    /// The one surface identity: who sent it, verified how, and where it answers.
    /// Unset is unauthenticated, remote-marked provenance (`TurnEnvelope.current`).
    public var envelope: TurnEnvelope? {
        get { self[EnvelopePart.self] }
        set {
            self[EnvelopePart.self] = newValue
            traceReplyRoute = { turn in
                let route = turn.replyRoute
                return (route?.destinationId, route?.threadId)
            }
        }
    }
    public var replyRoute: TurnEnvelope.DeliveryRoute? { envelope?.deliveryRoute }
    /// The current request's words only; history and tool results never fill it.
    public var userText: String? {
        get { self[UserTextPart.self] }
        set { self[UserTextPart.self] = newValue }
    }
    public var replyStreamRendersCards: Bool {
        get { self[RendersCardsPart.self] }
        set { self[RendersCardsPart.self] = newValue }
    }
    /// Whether a quoted setting request is the user's own; nil rejects the quote.
    public var settingRequestEvidence: (@Sendable (String, JSONValue, JSONValue, String) async -> Bool?)? {
        get { self[SettingEvidencePart.self] }
        set { self[SettingEvidencePart.self] = newValue }
    }
    /// The user's own ask this turn acts on, when the user started it at a door that is theirs and no untrusted agent steers it: the
    /// user's own message (and any of theirs that joined it while it ran, or the one a card's answer continues). Every lever, raise and
    /// change reserved for the user that the agent calls in such a turn runs on it, as the user's act. Nil on any other turn.
    public var personsAsk: (@Sendable () async -> String?)? {
        get { self[PersonsAskPart.self] }
        set { self[PersonsAskPart.self] = newValue }
    }
    public var origin: ChatMessageOrigin? {
        get { self[OriginPart.self] }
        set { self[OriginPart.self] = newValue }
    }
    /// Where the turn arrived, which each row it writes as its own records as its source (`ChatThreadKind.transcriptSource`), the same meaning
    /// a phone row's `ios` carries. A recorded origin names it, since a trusted bridge authorizes through `chat` yet arrived on `agent-bridge`;
    /// an ingress that records no origin (this Mac's chat, the phone, Telegram) arrived on the surface it authorizes through.
    public func arrivalSurface(authorizing surface: String) -> String { origin?.surface ?? surface }
    public var rows: TurnRows {
        get { self[RowsPart.self] }
        set { self[RowsPart.self] = newValue }
    }
    public var runtime: ChatTurnRuntimeContext.Active? {
        get { self[RuntimePart.self] }
        set { self[RuntimePart.self] = newValue }
    }
    public var replyChoices: ReplyChoices? {
        get { self[ReplyChoicesPart.self] }
        set { self[ReplyChoicesPart.self] = newValue }
    }
    package var execution: ChatTurnExecution? {
        get { self[ExecutionPart.self] }
        set { self[ExecutionPart.self] = newValue }
    }
    public var peerSteering: PeerDataTaint? {
        get { self[PeerSteeringPart.self] }
        set { self[PeerSteeringPart.self] = newValue }
    }
    package init(admitting root: URL, id: String, run: String, session: String?) {
        self.init(root: root, id: id, run: run, session: session)
        self[TurnTraceEvent.Steering.self] = Self.traceSteering
    }

    private static func traceSteering(_ turn: Turn) -> String? {
        if let source = turn.peerSteering?.sourceDescription(dataRoot: turn.dataRoot), !source.isEmpty { return source }
        let envelope = TurnEnvelope.current(turn: turn, surface: "")
        guard PeerTurnEffectPolicy.isPeerBridge(surface: envelope.surface), !PeerDataTaint.trustedTurn(turn) else { return nil }
        return PeerDataTaint.attestedPeerID(turn: turn).map { "peer:" + $0 } ?? "another agent"
    }
    public func steeringStamp(sources: [String] = []) -> [String] {
        var sources = sources + (peerSteering?.checkpointSources ?? []) + (peerSteering?.elevatedSources ?? [])
            + (origin?.peerSources ?? []) + (origin?.elevatedPeerSources ?? [])
        let agents = [origin?.agent, envelope?.agent].compactMap { $0 }.filter { $0 != "self" }
        sources += agents.map { $0.isEmpty ? "another agent" : $0 }
        if originPrincipal.hasPrefix("agent:") { sources.append(String(originPrincipal.dropFirst(6))) }
        if [origin?.surface, envelope?.surface].compactMap({ $0 }).contains(where: { PeerTurnEffectPolicy.isPeerBridge(surface: $0) }) {
            sources.append(PeerDataTaint.attestedPeerID(turn: self).map { "peer:" + $0 } ?? agents.first ?? "another agent")
        }
        return Array(Set(sources.map { $0.isEmpty ? "unknown" : $0 })).sorted()
    }
    public var untrustedSteering: Bool {
        guard !steeringStamp().isEmpty else { return false }
        if peerSteering?.hasUntrustedSteering(dataRoot: dataRoot) == true { return true }
        let carried = (origin?.peerSources ?? []) + (origin?.elevatedPeerSources ?? [])
        let read = PeerDataTaint.readTrust(dataRoot, carried)
        if carried.contains(where: { !read.ownerTrusts($0) }) { return true }
        let surfaces = [origin?.surface, envelope?.surface].compactMap { $0 }
        let agentCaller = [origin?.agent, envelope?.agent].contains { $0 != nil && $0 != "self" }
            || originPrincipal.hasPrefix("agent:") || surfaces.contains { PeerTurnEffectPolicy.isPeerBridge(surface: $0) }
        return agentCaller && !PeerDataTaint.trustedTurn(self)
    }
    public var notices: (@Sendable (String, String) async -> Void)? {
        get { self[NoticesPart.self] }
        set { self[NoticesPart.self] = newValue }
    }
    /// The originating principal, independent of the turn's door or carried steering.
    public var originPrincipal: String {
        if let origin, origin.authored != .agent { return "person" }
        if let agent = origin?.agent ?? envelope?.agent { return agent == "self" ? "self" : "agent:" + agent }
        return origin?.authored == .agent ? "agent:unknown" : "person"
    }
}
