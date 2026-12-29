import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ReplyCompletionLedger+Kept.swift` | A reply's row in `Asked`: how it stands, whether it is still open, a former life's shown as stopped, and what is owed for it written to its experience; and what every door together says of a run's delivery |

extension ReplyCompletionLedger {
    static let doors: [Asked.Door] = [.claudeReply, .contactReply, .humanReply, .mirrorReply]
    static let delegationDoors: [Asked.Door] = [.claudeReply, .contactReply]
    static let evidence = "codex-completion-lifecycle"

    static func replyIsOwed(_ status: String?) -> Bool { status == "owed" || status == "sent_unconfirmed" }

    func load(_ deliveryId: String) throws -> State? {
        do {
            guard let saved = try Asked.at(dataRoot).row(door, State.key(deliveryId)) else { return nil }
            return try State(saved).reading(life: DataRootLife.current(in: dataRoot))
        } catch let error as Asked.Unreadable {
            nativeLog("Reply %@: %@", deliveryId, error.localizedDescription)
            throw LifecycleError.corruptReceipt
        }
    }

    func write(_ state: State) throws {
        let asked = Asked.at(dataRoot)
        try asked.save(door, state.kept())
        if let session = state.sentFrom, state.journalArrival != nil { AgentMessageStanding.Moved.post(session) }
        if !carrying(state.deliveryId, changed: true) {
            StoreChangeBus.shared.emit(StoreChange(store: .replyDelivery, path: Asked.url(dataRoot)))
        }
        try Self.project(state, dataRoot: dataRoot)
    }

    static func project(_ state: State, dataRoot: URL, born: Bool = true) throws {
        let status = try state.reading(life: DataRootLife.current(in: dataRoot)).status
        guard let status, state.response != nil || ["failed_before_answer", "let_go", "delivered", "stopped"].contains(status) else { return }
        let phase: Owed.Phase = switch status {
        case "delivered": .accepted
        case "let_go", "stopped": .letGo(.abandoned)
        default: .owed
        }
        let who = state.principal.map { "agent:" + $0 }
            ?? state.route.map { "route:" + $0.surface } ?? "route:unknown"
        Owed.record(dataRoot, id: state.deliveryId, kind: .message, key: "deliver", to: who, phase: phase,
            evidence: [.init(source: evidence, id: state.deliveryId), .init(source: "run", id: state.response?.runId ?? state.responseRunId)],
            born: born && status != "stopped")
    }

    static func arrivals(in session: String?, root: URL) throws -> [String: String] {
        let source = session == nil ? " IS NOT NULL" : " = ?"
        let arguments: StatementArguments = if let session { [session] } else { [] }
        let kept = try Asked.at(root).rows([.humanReply], where: """
            state = 'delivered' AND json_valid(facts) AND json_extract(facts, '$.sentFrom')
            """ + source, arguments, answers: false)
        var arrivals: [String: String] = [:]
        for saved in kept {
            guard let state = try? State(saved.row), let arrival = state.journalArrival else { continue }
            arrivals[state.deliveryId] = arrival
        }
        return arrivals
    }

    static func earlier(_ name: String, _ bytes: Data) throws -> Asked.Kept {
        let state = try JSONDecoder().decode(State.self, from: bytes)
        guard state.schema == State.schema, State.key(state.deliveryId) == name else { throw LifecycleError.corruptReceipt }
        return try state.kept()
    }

    static func permitsDelivery(sessionId: String?, runId: String?, dataRoot: URL) throws -> Bool {
        guard let sessionId, let runId else { return true }
        let life = try DataRootLife.current(in: dataRoot)
        return try Asked.at(dataRoot).rows(doors, where: """
            state IN ('stopped', 'let_go', 'owed', 'sent_unconfirmed', 'failed_before_answer', 'claimed', 'not_started', 'outcome_unknown')
                AND json_extract(facts, '$.responseRunId') = ?
            """, [runId], answers: false).allSatisfy {
            let state = try State($0.row).reading(life: life)
            return state.permitsDelivery || (state.answeredIn ?? state.sessionId) != sessionId
        }
    }

    static func unsettledAnswerRuns(dataRoot: URL) throws -> Set<String> {
        let life = try DataRootLife.current(in: dataRoot)
        return Set(try Asked.at(dataRoot).rows(doors, where: "open AND state != 'delivered'", answers: false)
            .map { try State($0.row).reading(life: life) }
            .filter { !["delivered", "failed_before_answer", "let_go", "stopped"].contains($0.status ?? "") }.map(\.responseRunId))
    }

    func owedDigest(_ deliveryId: String) throws -> String? {
        guard let state = try load(deliveryId), Self.replyIsOwed(state.status) else { return nil }
        return state.requestDigest
    }

    static func letGoUnkept(dataRoot: URL) async throws {
        let owed = try await ExperienceStore.at(dataRoot).open(kind: .message).filter { row in
            row.owes["deliver"]?.phase.isSettled == false && row.evidence.contains { $0.source == evidence && $0.id == row.id }
        }
        guard !owed.isEmpty else { return }
        let kept = Set(try Asked.at(dataRoot).rows(doors, where: "key IN (SELECT value FROM json_each(?))",
                                                   [try Asked.text(owed.map { State.key($0.id) })], answers: false).map { $0.row.key }
            + Asked.at(dataRoot).unread(doors).map(\.key))
        for row in owed where !kept.contains(State.key(row.id)) {
            Owed.record(dataRoot, id: row.id, kind: .message, key: "deliver", to: "route:unknown", phase: .letGo(.abandoned),
                        evidence: [.init(source: evidence, id: row.id)], born: false)
        }
    }
}

extension ReplyCompletionLedger.State {

    static func key(_ deliveryId: String) -> String { CausalTransitionEvidence.opaqueIdentity(deliveryId) }

    init(_ row: Asked.Kept) throws {
        self = try Asked.value(row.facts)
        guard schema == Self.schema, Self.key(deliveryId) == row.key else { throw ReplyCompletionLedger.LifecycleError.corruptReceipt }
        if let answer = row.answer, !answer.isEmpty { response = try Asked.value(answer) }
    }

    func kept() throws -> Asked.Kept {
        var facts = self
        facts.response = nil
        if let response {
            facts.responseRunId = response.runId
            facts.answeredIn = response.sessionId
        }
        return Asked.Kept(key: Self.key(deliveryId), digest: requestDigest, state: status ?? phase.rawValue,
                          at: NativeTimestampFormat.parseISO8601FractionalFirst(updatedAt) ?? Date(), open: isOpen,
                          ages: phase == .settled && delivery?.status == "completed" && !isOpen,
                          facts: try Asked.text(facts), answer: try response.map { try Asked.text($0) })
    }

    var status: String? {
        if phase == .stopped { return "stopped" }
        if delivery?.status == "let_go" { return "let_go" }
        if phase == .failedBeforeAnswer || delivery?.status == "failed_before_answer" { return "failed_before_answer" }
        if delivery?.status == "completed" { return "delivered" }
        let sent = artifacts.values.map(\.phase)
        if delivery?.status == "sent_unconfirmed" || sent.contains(where: { $0 == .dispatchStarted || $0 == .outcomeUnknown }) {
            return "sent_unconfirmed"
        }
        if !sent.isEmpty, sent.allSatisfy({ $0 == .accepted }), let response,
           response.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || artifacts["\(deliveryId):text"] != nil,
           (response.attachments ?? []).enumerated().allSatisfy({ index, attachment in
               artifacts.keys.contains { $0.hasPrefix("\(deliveryId):attachment:\(index):\(attachment.id):") }
           }) { return "delivered" }
        if sent.contains(.accepted) { return "sent_unconfirmed" }
        return response == nil ? nil : "owed"
    }

    var journalArrival: String? {
        guard sentFrom != nil, deliveryId.hasPrefix("human-reply:"), responseRunId == deliveryId,
              delivery?.delivery == "route_journal", delivery?.status == "completed",
              route?.kind == .telegram || route?.kind == .slack,
              let at = NativeTimestampFormat.parseISO8601FractionalFirst(updatedAt), at <= Date() else { return nil }
        return "Arrived at the destination · " + NativeTimestampFormat.local(at)
    }

    var routeSettled: Bool {
        guard let delivery else { return false }
        if delivery.delivery == "route_journal" { return ["completed", "sent_unconfirmed"].contains(delivery.status) }
        return delivery.status == "completed" && ["shown_inline", "silence"].contains(delivery.delivery)
    }

    var permitsDelivery: Bool { phase != .stopped && delivery?.status != "let_go" }

    var isOpen: Bool {
        switch status {
        case nil: phase != .settled
        case "delivered": response != nil && route?.kind?.hasRedeliveryOwner == true && !routeSettled
        case "let_go", "stopped": false
        default: true
        }
    }

    func reading(life: String) -> Self {
        guard DataRootLife.life(of: lifeID) != life, !["delivered", "let_go"].contains(status ?? "") else { return self }
        var row = self
        row.phase = .stopped
        row.detail = DataRootLife.stoppedReason
        row.delivery = AgentBridgeCompletionDelivery(status: "stopped", surface: route?.surface ?? "",
            delivery: delivery?.delivery ?? "", artifactCount: delivery?.artifactCount ?? 0,
            attempts: delivery?.attempts ?? 0, reason: DataRootLife.stoppedReason)
        return row
    }

    private static let transcriptOrigins = TranscriptOrigins()

    func knownPrincipal(dataRoot: URL) throws -> String? {
        if let principal { return principal }
        guard let session = answeredIn ?? sessionId, NativeAgentChatSessionID.normalizedPathComponent(session) == session else { return nil }
        return try Self.transcriptOrigins.agent(forRun: responseRunId, in: DataRootPaths.liveTranscript(session, in: dataRoot))
    }
}
