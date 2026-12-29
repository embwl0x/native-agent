import PersistenceCore
import SenseCore
import Foundation
import GRDB
import NativeAgentShared
import NativeAgentCore
// Blueprint: | `ReplyCompletionLedger.swift` | What becomes of each reply, kept in `Asked` under one door: digest claims, saved answers, uncertain outcomes, stops and recovery from the transcript |

public struct ReplyCompletionLedger: Sendable {
    public enum ClaimDecision: Sendable, Equatable {
        case start
        case cached(ChatResponse)
        case settled(AgentBridgeCompletionDelivery?)
        case inProgress
        case outcomeUnknown
        case conflict
    }

    public enum LifecycleError: Error, LocalizedError {
        case claimMissing
        case corruptReceipt
        case responseMissing
        case requestConflict

        public var errorDescription: String? {
            switch self {
            case .claimMissing: return "Codex completion claim is missing."
            case .corruptReceipt: return "Codex completion lifecycle state is unreadable."
            case .responseMissing: return "Codex completion response is not durably cached."
            case .requestConflict: return "Codex completion id was reused for different content."
            }
        }
    }

    enum CompletionPhase: String, Codable, Sendable {
        case notStarted = "not_started"
        case claimed
        case responseCached = "response_cached"
        case outcomeUnknown = "outcome_unknown"
        case settled
        case failedBeforeAnswer = "failed_before_answer"
        case stopped
    }

    enum ArtifactPhase: String, Codable, Sendable, Hashable {
        case reserved
        case preDispatchFailed = "pre_dispatch_failed"
        case dispatchStarted = "dispatch_started"
        case accepted
        case rejected
        case outcomeUnknown = "outcome_unknown"
    }

    struct ArtifactState: Codable, Sendable {
        var id: String
        var kind: String
        var retrySafe: Bool
        var phase: ArtifactPhase
        var ownerInstanceId: String
        var detail: String?
        var updatedAt: String
    }

    struct State: Codable, Sendable {
        static let schema = "codex-completion-lifecycle.v2"

        var schema: String = Self.schema
        var lifeID: String? = nil
        var deliveryId: String
        var requestDigest: String
        var sessionId: String?
        var phase: CompletionPhase
        var ownerInstanceId: String
        var response: ChatResponse?
        var artifacts: [String: ArtifactState]
        var delivery: AgentBridgeCompletionDelivery?
        var detail: String?
        var updatedAt: String
        var responseRunId: String
        var route: AgentBridgeCompletionRoute? = nil
        var principal: String? = nil
        var source: String? = nil
        var answeredIn: String? = nil
        var sentFrom: String? = nil
    }

    public static let processOwnerInstanceId = UUID().uuidString

    let door: Asked.Door
    let ownerInstanceId: String
    let dataRoot: URL
    typealias SavedReplyReader = @Sendable (URL, String, String, String, String?) async throws -> ChatResponse?
    private let readSavedReply: SavedReplyReader

    init(door: Asked.Door, ownerInstanceId: String = ReplyCompletionLedger.processOwnerInstanceId, dataRoot: URL,
         readSavedReply: @escaping SavedReplyReader = { root, session, run, delivery, digest in
             try await TurnRunner.savedReply(dataRoot: root, sessionId: session, runId: run, deliveryId: delivery, requestDigest: digest)
         }) {
        self.door = door
        self.ownerInstanceId = ownerInstanceId
        self.dataRoot = dataRoot
        self.readSavedReply = readSavedReply
    }

    func holding<Value: Sendable>(_ deliveryId: String, _ body: @Sendable () async throws -> Value) async throws -> Value {
        try await Asked.at(dataRoot).holding(door, State.key(deliveryId), body)
    }

    public func claim(
        deliveryId: String,
        requestDigest: String,
        sessionId: String? = nil,
        responseRunId: String,
        route: AgentBridgeCompletionRoute? = nil,
        principal: String? = nil,
        source: String? = nil,
        sentFrom: String? = nil
    ) async throws -> ClaimDecision {
        try await holding(deliveryId) {
            let state = try load(deliveryId)
            guard var state else {
                var created = State(
                    deliveryId: deliveryId,
                    requestDigest: requestDigest,
                    sessionId: sessionId,
                    phase: .claimed,
                    ownerInstanceId: ownerInstanceId,
                    response: nil,
                    artifacts: [:],
                    delivery: nil,
                    detail: nil,
                    updatedAt: Self.nowISO(),
                    responseRunId: responseRunId
                )
                created.lifeID = try DataRootLife.current(in: dataRoot)
                created.route = route
                created.principal = principal
                created.source = source
                created.sentFrom = sentFrom
                try write(created)
                return ClaimDecision.start
            }
            guard state.requestDigest == requestDigest else { return .conflict }
            if let route, let saved = state.route, route != saved { return .conflict }
            if state.phase == .claimed || state.phase == .notStarted || state.phase == .outcomeUnknown,
               responseRunId != state.responseRunId { return .conflict }
            if let storedSession = state.sessionId,
               let sessionId,
               storedSession != sessionId { return .conflict }
            guard state.route == route else { return .conflict }
            switch state.phase {
            case .notStarted:
                state.phase = .claimed
                state.ownerInstanceId = ownerInstanceId
                state.responseRunId = responseRunId
                state.detail = nil
                state.updatedAt = Self.nowISO()
                try write(state)
                return .start
            case .responseCached:
                guard let response = state.response else { throw LifecycleError.corruptReceipt }
                return .cached(response)
            case .stopped:
                return .settled(state.delivery)
            case .settled, .failedBeforeAnswer:
                if state.delivery?.status == "let_go" { return .settled(state.delivery) }
                if let response = state.response { return .cached(response) }
                return .settled(state.delivery)
            case .outcomeUnknown:
                if let recovery = try await recover(state, detail: state.detail) { return recovery }
                state.phase = .failedBeforeAnswer
                state.delivery = AgentBridgeCompletionDelivery(status: "failed_before_answer", surface: "", delivery: "transcript",
                    artifactCount: 0, attempts: 0, reason: state.detail)
                state.updatedAt = Self.nowISO()
                try write(state)
                return .settled(state.delivery)
            case .claimed:
                guard state.ownerInstanceId != ownerInstanceId else { return .inProgress }
                if let recovery = try await recover(state) { return recovery }
                state.phase = .outcomeUnknown
                state.ownerInstanceId = ownerInstanceId
                state.detail = "interrupted_after_claim_before_cached_response"
                state.updatedAt = Self.nowISO()
                try write(state)
                return .outcomeUnknown
            }
        }
    }

    func attachRoute(_ route: AgentBridgeCompletionRoute, deliveryId: String, requestDigest: String, sessionId: String) async throws -> Bool {
        try await holding(deliveryId) {
            guard var state = try load(deliveryId), state.route == nil else { return false }
            try Self.requireDigest(state, requestDigest)
            guard state.sessionId == sessionId, state.response != nil, state.artifacts.isEmpty,
                  state.delivery?.status == "owed" || (state.phase == .responseCached && state.delivery == nil) else {
                throw LifecycleError.requestConflict
            }
            state.route = route
            state.updatedAt = Self.nowISO()
            try write(state)
            return true
        }
    }

    public func markNotStarted(deliveryId: String, requestDigest: String,
                               detail: String = "bridge_admission_full_before_model_start") async throws {
        try await holding(deliveryId) {
            guard var state = try load(deliveryId) else { throw LifecycleError.claimMissing }
            try Self.requireDigest(state, requestDigest)
            guard state.phase == .claimed, state.ownerInstanceId == ownerInstanceId,
                  state.response == nil, state.artifacts.isEmpty else { throw LifecycleError.requestConflict }
            state.phase = .notStarted
            state.detail = Self.safeDetail(detail)
            state.updatedAt = Self.nowISO()
            try write(state)
        }
    }

    public func cacheResponse(
        _ response: ChatResponse,
        deliveryId: String,
        requestDigest: String,
        route: AgentBridgeCompletionRoute? = nil,
        stopped: Bool = false
    ) async throws {
        try await holding(deliveryId) {
            guard var state = try load(deliveryId) else { throw LifecycleError.claimMissing }
            try Self.requireDigest(state, requestDigest)
            let wasStopped = state.phase == .stopped
            let stopping = stopped || wasStopped || response.terminalState == .stopped
            if state.phase == .responseCached || state.phase == .settled,
               !stopping || ["completed", "let_go"].contains(state.delivery?.status ?? "") {
                guard state.response == response else { throw LifecycleError.requestConflict }
                return
            }
            guard [.claimed, .responseCached, .settled, .stopped].contains(state.phase) else { throw LifecycleError.claimMissing }
            guard state.responseRunId == response.runId else { throw LifecycleError.requestConflict }
            if let saved = state.response, saved != response { throw LifecycleError.requestConflict }
            state.ownerInstanceId = ownerInstanceId
            state.response = response
            state.responseRunId = response.runId
            if let route { state.route = route }
            if stopping {
                Self.stop(&state, detail: "turn_stopped")
            } else {
                state.phase = .responseCached
                state.detail = nil
            }
            state.updatedAt = Self.nowISO()
            try write(state)
        }
    }

    public func markOutcomeUnknown(
        deliveryId: String,
        requestDigest: String,
        detail: String
    ) async throws {
        try await holding(deliveryId) {
            guard var state = try load(deliveryId) else { throw LifecycleError.claimMissing }
            try Self.requireDigest(state, requestDigest)
            guard state.phase == .claimed else { return }
            state.phase = .outcomeUnknown
            state.ownerInstanceId = ownerInstanceId
            state.detail = Self.safeDetail(detail)
            state.updatedAt = Self.nowISO()
            try write(state)
        }
    }

    public func reconcileInterruptedClaims() async throws {
        for saved in try Asked.at(dataRoot).rows([door], where: "open", answers: false) {
            guard let known = try? State(saved.row), isInterrupted(known) else { continue }
            do {
                try await holding(known.deliveryId) {
                    guard var state = try load(known.deliveryId), isInterrupted(state), try await recover(state) == nil else { return }
                    state.phase = .failedBeforeAnswer
                    state.delivery = AgentBridgeCompletionDelivery(status: "failed_before_answer", surface: "", delivery: "transcript",
                        artifactCount: 0, attempts: 0, reason: state.detail)
                    state.ownerInstanceId = ownerInstanceId
                    state.detail = "failed_before_answer"
                    state.updatedAt = Self.nowISO()
                    try write(state)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { nativeLog("Reply %@ could not be recovered: %@", known.deliveryId, error.localizedDescription) }
        }
    }

    private func isInterrupted(_ state: State) -> Bool {
        state.phase == .outcomeUnknown || state.phase == .claimed && state.ownerInstanceId != ownerInstanceId
    }

    func attentionReturnState(_ batch: Attention.Batch) async throws -> Attention.BatchEnd.Status? {
        try await holding(batch.deliveryID) {
            guard var state = try load(batch.deliveryID) else { return nil }
            try Self.requireDigest(state, batch.digest)
            if isInterrupted(state) {
                _ = try await recover(state)
                guard let recovered = try load(batch.deliveryID) else { throw LifecycleError.claimMissing }
                state = recovered
            }
            if state.response?.terminalState == .stopped, state.phase != .stopped {
                Self.stop(&state, detail: "turn_stopped")
                try write(state)
            }
            if state.phase == .stopped { return .stopped }
            if Self.hasAcceptedAttentionReturn(state) { return .completed }
            if [.claimed, .outcomeUnknown].contains(state.phase), let sessionId = state.sessionId,
               try TurnRunner.hasResumableReplyCheckpoint(dataRoot: dataRoot, sessionId: sessionId,
                   runId: state.responseRunId) {
                return .completed
            }
            throw LifecycleError.responseMissing
        }
    }

    func stopReturn(_ batch: Attention.Batch) async throws -> Attention.BatchEnd.Status {
        try await holding(batch.deliveryID) {
            let existing = try load(batch.deliveryID)
            var state = existing ?? State(deliveryId: batch.deliveryID, requestDigest: batch.digest, sessionId: batch.route,
                phase: .stopped, ownerInstanceId: ownerInstanceId, response: nil, artifacts: [:], delivery: nil, detail: nil,
                updatedAt: Self.nowISO(), responseRunId: CausalTransitionEvidence.opaqueIdentity(batch.deliveryID))
            try Self.requireDigest(state, batch.digest)
            guard state.sessionId == batch.route else { throw LifecycleError.requestConflict }
            if state.delivery?.status == "completed" { return .completed }
            if state.delivery?.status == "let_go" { return Self.hasAcceptedAttentionReturn(state) ? .completed : .stopped }
            if existing == nil {
                state.lifeID = try DataRootLife.current(in: dataRoot)
                state.source = Attention.stream
                state.principal = "self"
            }
            Self.stop(&state, detail: "turn_stopped")
            state.ownerInstanceId = ownerInstanceId
            try write(state)
            if state.response == nil, let response = try await recoverTranscriptResponse(deliveryId: batch.deliveryID,
                requestDigest: batch.digest, sessionId: state.sessionId, runId: state.responseRunId) {
                state.response = response
                try write(state)
            }
            return .stopped
        }
    }

    private static func hasAcceptedAttentionReturn(_ state: State) -> Bool {
        if let response = state.response, response.terminalState != .stopped, response.terminalState != .failed { return true }
        return state.delivery?.status == "completed" || state.delivery?.status == "steered"
    }

    private static func stop(_ state: inout State, detail: String) {
        state.phase = .stopped
        state.detail = Self.safeDetail(detail)
        state.delivery = AgentBridgeCompletionDelivery(status: "stopped", surface: state.route?.surface ?? "",
            delivery: "transcript", artifactCount: state.artifacts.values.filter { $0.phase == .accepted }.count,
            attempts: state.delivery?.attempts ?? 0, reason: state.detail)
        state.updatedAt = Self.nowISO()
    }

    public func reconciliationRows() async throws -> [(id: String, digest: String, status: String, response: ChatResponse?,
        route: AgentBridgeCompletionRoute?, routeSettled: Bool, principal: String?)] {
        let owing = Set(try await ExperienceStore.at(dataRoot).openIDs().map(State.key))
        let life = try DataRootLife.current(in: dataRoot)
        var rows: [(String, String, String, ChatResponse?, AgentBridgeCompletionRoute?, Bool, String?)] = []
        for saved in try Asked.at(dataRoot).rows([door], where: "open OR key IN (SELECT value FROM json_each(?))",
                                                 [try Asked.text(Array(owing))]) {
            var state: State
            do { state = try State(saved.row).reading(life: life) }
            catch {
                nativeLog("Reply record %@ does not read: %@", saved.row.key, String(describing: error))
                continue
            }
            let recorded = saved.row.state
            if saved.row.open, state.response?.terminalState == .stopped || state.status.map({ $0 != recorded || !state.isOpen }) == true {
                let id = state.deliveryId
                guard let current = try await holding(id, { () async throws -> State? in
                    guard var state = try load(id) else { return nil }
                    if state.phase != .stopped, state.response?.terminalState == .stopped, state.isOpen { Self.stop(&state, detail: "turn_stopped") }
                    if state.status.map({ $0 != recorded || !state.isOpen }) == true { try write(state) }
                    return state
                }) else { continue }
                state = current
            }
            let status = state.status ?? recorded
            let terminal = ["delivered", "let_go", "stopped"].contains(status)
            if !terminal || owing.contains(saved.row.key) { try Self.project(state, dataRoot: dataRoot, born: !terminal) }
            if saved.row.open, let route = state.route, route.kind == .telegram, Self.replyIsOwed(status),
               state.ownerInstanceId != ownerInstanceId || state.phase == .settled || state.detail != nil {
                guard let release = carry(state.deliveryId) else { continue }
                defer { release() }
                do {
                    guard let latest = try load(state.deliveryId), latest.status == state.status, latest.phase == state.phase,
                          latest.requestDigest == state.requestDigest, latest.route == route else { continue }
                    if try await settleTelegramReceipt(latest, route: route) { continue }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    nativeLog("Telegram receipt %@ could not be settled: %@", state.deliveryId, error.localizedDescription)
                    continue
                }
            }
            guard state.status != nil else { continue }
            rows.append((state.deliveryId, state.requestDigest, status, state.response, state.route, state.routeSettled, state.principal))
        }
        return rows
    }

    static func requireDigest(_ state: State, _ digest: String) throws {
        guard state.requestDigest == digest else { throw LifecycleError.requestConflict }
    }

    private func recover(_ state: State,
                         detail: String? = "recovered_from_canonical_assistant_transcript") async throws -> ClaimDecision? {
        if let response = try await recoverTranscriptResponse(deliveryId: state.deliveryId, requestDigest: state.requestDigest,
            sessionId: state.sessionId, runId: state.responseRunId),
            response.terminalState != .failed {
            var state = state
            state.response = response
            state.ownerInstanceId = ownerInstanceId
            if response.terminalState == .stopped {
                Self.stop(&state, detail: "turn_stopped")
            } else {
                state.phase = .responseCached
                state.detail = detail
            }
            state.updatedAt = Self.nowISO()
            try write(state)
            return state.phase == .stopped ? .settled(state.delivery) : .cached(response)
        }
        return try hasReplyCheckpoint(for: state) ? .inProgress : nil
    }

    private func hasReplyCheckpoint(for state: State) throws -> Bool {
        guard let sessionId = state.sessionId else { return false }
        let runId = state.responseRunId
        return try TurnRunner.hasReplyCheckpoint(dataRoot: dataRoot, sessionId: sessionId, runId: runId)
    }

    private func recoverTranscriptResponse(
        deliveryId: String, requestDigest: String?, sessionId: String?, runId: String
    ) async throws -> ChatResponse? {
        guard let sessionId,
              NativeAgentChatSessionID.normalizedPathComponent(sessionId) != nil
        else { return nil }
        return try await readSavedReply(dataRoot, sessionId, runId, deliveryId, requestDigest)
    }

    private static func safeDetail(_ raw: String) -> String {
        String(NativeAppSecretRedactor.redactText(raw)
            .replacingOccurrences(of: "\n", with: " ")
            .prefix(500))
    }

    static func nowISO() -> String {
        NativeTimestampFormat.plainZulu(Date())
    }
}
