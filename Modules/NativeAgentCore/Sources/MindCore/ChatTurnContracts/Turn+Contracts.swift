import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
import Synchronization
// Blueprint: | `Turn+Contracts.swift` | Turn admission, execution, sinks, message-decision evidence, rows and one live trust read per steering decision |

package final class MessageDecisionCalls: Sendable {
    private let otherCallStarted = Atomic(false)
    package var hasOtherCallStarted: Bool { otherCallStarted.load(ordering: .acquiring) }
    package func noteOtherCallStarted() { otherCallStarted.store(true, ordering: .releasing) }
    package init() {}
}

public struct TurnRows: Sendable, Equatable {
    public var hiddenInput: TurnCheckpoint.HiddenInput?
    public var threadKind: ChatThreadKind?
    public var ownedSessionID: String?
    public var replacementAssistantMessageID: String?
    public var replacementUserMessageID: String?
    public var codexCompletion: CodexCompletionTranscriptBinding?
    public var pinnedUserMessageID: String?
    public var importedMessageCreatedAt: String?
    public var questionRunID: String?
    public var inHand: InHand?
    public var heardTo: HeardTo?
    public var viewpoint: MessageViewpoint?
    public var draftRevision: DraftRevision?
    public init() {}
}

private enum OwnWorkPart: TurnPart { static let unset = false }
private enum EnvelopePart: TurnPart { static let unset: TurnEnvelope? = nil }
private enum UserTextPart: TurnPart { static let unset: String? = nil }
private enum RendersCardsPart: TurnPart { static let unset = false }
private enum SettingEvidencePart: TurnPart {
    static let unset: (@Sendable (String, JSONValue, JSONValue, String) async -> Bool?)? = nil
}
private enum PersonsAskPart: TurnPart { static let unset: (@Sendable () async -> PersonsWords?)? = nil }
private enum AttributionPart: TurnPart {
    static let unset: (id: String, value: MessageAttribution)? = nil
}
private enum OriginPart: TurnPart { static let unset: ChatMessageOrigin? = nil }
private enum RowsPart: TurnPart { static let unset = TurnRows() }
private enum RuntimePart: TurnPart { static let unset: ChatTurnRuntimeContext.Active? = nil }
private enum ReplyChoicesPart: TurnPart { static let unset: ReplyChoices? = nil }
private enum ExecutionPart: TurnPart { static let unset: ChatTurnExecution? = nil }
private enum PeerSteeringPart: TurnPart { static let unset: PeerDataTaint? = nil }
private enum NoticesPart: TurnPart { static let unset: (@Sendable (String, String) async -> Void)? = nil }
private enum MessageDecisionCallsPart: TurnPart { static let unset: MessageDecisionCalls? = nil }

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
    package var looksFresh: Bool { rows.hiddenInput?.fresh == true }
    public var replyIsTextOnly: Bool {
        !(replyStreamRendersCards && (replyRoute?.rendersInlineCards ?? true))
    }
    package var ownWork: Bool {
        get { self[OwnWorkPart.self] }
        set { self[OwnWorkPart.self] = newValue }
    }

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
    public var userText: String? {
        get { self[UserTextPart.self] }
        set { self[UserTextPart.self] = newValue }
    }
    public var replyStreamRendersCards: Bool {
        get { self[RendersCardsPart.self] }
        set { self[RendersCardsPart.self] = newValue }
    }
    public var settingRequestEvidence: (@Sendable (String, JSONValue, JSONValue, String) async -> Bool?)? {
        get { self[SettingEvidencePart.self] }
        set { self[SettingEvidencePart.self] = newValue }
    }
    public var personsAsk: (@Sendable () async -> PersonsWords?)? {
        get { self[PersonsAskPart.self] }
        set { self[PersonsAskPart.self] = newValue }
    }
    package var messageAttribution: MessageAttribution? {
        get {
            guard let entry = self[AttributionPart.self], entry.id == id else { return nil }
            return entry.value
        }
        set { self[AttributionPart.self] = newValue.map { (id, $0) } }
    }
    public var origin: ChatMessageOrigin? {
        get { self[OriginPart.self] }
        set { self[OriginPart.self] = newValue }
    }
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
        let stamp = Set(sources.map { $0.isEmpty ? "unknown" : $0 })
        let named = stamp.contains { $0.hasPrefix("peer:") }
        return stamp.filter { !named || !PeerDataTaint.standsForUnnamedPeer($0) }.sorted()
    }
    public var untrustedSteering: Bool {
        hasUntrustedSteering(requiringTrustedCaller: false)
    }
    package func hasUntrustedSteering(requiringTrustedCaller: Bool) -> Bool {
        steeringDecision(requiringTrustedCaller: requiringTrustedCaller, stamp: []).untrusted
    }
    package var steeringAuthority: (trusted: [String], untrusted: Bool) {
        steeringDecision(requiringTrustedCaller: false, stamp: steeringStamp())
    }
    private func steeringDecision(requiringTrustedCaller: Bool, stamp: [String]) -> (trusted: [String], untrusted: Bool) {
        let sources = (peerSteering?.checkpointSources ?? []) + (origin?.peerSources ?? []) + (origin?.elevatedPeerSources ?? [])
        let surfaces = [origin?.surface, envelope?.surface].compactMap { $0 }
        let checkCaller = requiringTrustedCaller || [origin?.agent, envelope?.agent].contains { $0 != nil && $0 != "self" }
            || originPrincipal.hasPrefix("agent:") || surfaces.contains { PeerTurnEffectPolicy.isPeerBridge(surface: $0) }
        guard checkCaller || !sources.isEmpty || !stamp.isEmpty else { return ([], false) }
        let candidates = checkCaller ? PeerDataTaint.trustedTurnCandidates(self) : []
        lazy var read = PeerDataTaint.readTrust(dataRoot, sources + candidates + stamp)
        let trusted = stamp.isEmpty ? [] : stamp.filter(read.ownerTrusts)
        let untrusted = sources.contains { !read.ownerTrusts($0) }
            || (checkCaller && !PeerDataTaint.trustedCaller(candidates, trust: { read }))
        return (trusted, untrusted)
    }
    public var notices: (@Sendable (String, String) async -> Void)? {
        get { self[NoticesPart.self] }
        set { self[NoticesPart.self] = newValue }
    }
    public var originPrincipal: String {
        if let origin, origin.authored != .agent { return "person" }
        if let agent = origin?.agent ?? envelope?.agent { return agent == "self" ? "self" : "agent:" + agent }
        return origin?.authored == .agent ? "agent:unknown" : "person"
    }
}
