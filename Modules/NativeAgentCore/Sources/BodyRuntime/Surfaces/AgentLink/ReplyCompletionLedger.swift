import PersistenceCore
import SenseCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import Synchronization
// Blueprint: | `ReplyCompletionLedger.swift` | Digest claims, cached replies, uncertain outcomes, recovery and terminal receipt retention. |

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
        case quarantinedReceipt
        case responseMissing
        case requestConflict

        public var errorDescription: String? {
            switch self {
            case .claimMissing: return "Codex completion claim is missing."
            case .corruptReceipt: return "Codex completion lifecycle state is unreadable."
            case .quarantinedReceipt: return "Codex completion lifecycle state is quarantined."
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
    }


    private struct CachedFile: Sendable {
        let directory: URL
        let stamp: SnapshotTailOpLog.FileStamp
        let life: String
        let state: State
        let status: String?
        let routeSettled: Bool
    }

    private static let fileCache = Mutex<[URL: CachedFile]>([:])
    private static let stateListings = StampedMemo<URL, [URL]>(capacity: 16)

    public static let processOwnerInstanceId = UUID().uuidString
    static let retainedTerminalResponses = 256
    static let terminalResponseCompactionSlack = 32

    let receiptURL: URL
    let ownerInstanceId: String
    let dataRoot: URL
    typealias SavedReplyReader = @Sendable (URL, String, String, String, String?) async throws -> ChatResponse?
    private let readSavedReply: SavedReplyReader

    private var stateDirectory: URL {
        receiptURL.deletingLastPathComponent()
            .appendingPathComponent("codex-completion-lifecycle", isDirectory: true)
    }


    var compactionMarkerURL: URL {
        stateDirectory.appendingPathComponent(".response-compaction-v3.json")
    }

    public init(
        receiptURL: URL,
        ownerInstanceId: String = ReplyCompletionLedger.processOwnerInstanceId,
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) {
        self.init(receiptURL: receiptURL, ownerInstanceId: ownerInstanceId, dataRoot: dataRoot) { root, session, run, delivery, digest in
            try await TurnRunner.savedReply(dataRoot: root, sessionId: session,
                runId: run, deliveryId: delivery, requestDigest: digest)
        }
    }

    init(receiptURL: URL, ownerInstanceId: String, dataRoot: URL, readSavedReply: @escaping SavedReplyReader) {
        self.receiptURL = receiptURL
        self.ownerInstanceId = ownerInstanceId
        self.dataRoot = dataRoot
        self.readSavedReply = readSavedReply
    }

    public func claim(
        deliveryId: String,
        requestDigest: String,
        sessionId: String? = nil,
        responseRunId: String,
        route: AgentBridgeCompletionRoute? = nil,
        principal: String? = nil,
        source: String? = nil
    ) async throws -> ClaimDecision {
        let path = stateURL(deliveryId)
        return try await DurableFiles.withFileLock(path) {
            let state = try await loadState(path)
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
                try await write(created, to: path)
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
                try await write(state, to: path)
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
                if let recovery = try await recover(state, at: path, detail: state.detail) { return recovery }
                state.phase = .failedBeforeAnswer
                state.delivery = AgentBridgeCompletionDelivery(status: "failed_before_answer", surface: "", delivery: "transcript",
                    artifactCount: 0, attempts: 0, reason: state.detail)
                state.updatedAt = Self.nowISO()
                try await write(state, to: path)
                return .settled(state.delivery)
            case .claimed:
                guard state.ownerInstanceId != ownerInstanceId else { return .inProgress }
                if let recovery = try await recover(state, at: path) { return recovery }
                state.phase = .outcomeUnknown
                state.ownerInstanceId = ownerInstanceId
                state.detail = "interrupted_after_claim_before_cached_response"
                state.updatedAt = Self.nowISO()
                try await write(state, to: path)
                return .outcomeUnknown
            }
        }
    }

    func attachRoute(_ route: AgentBridgeCompletionRoute, deliveryId: String, requestDigest: String, sessionId: String) async throws -> Bool {
        let path = stateURL(deliveryId)
        return try await DurableFiles.withFileLock(path) {
            guard var state = try await loadState(path), state.route == nil else { return false }
            try Self.requireDigest(state, requestDigest)
            guard state.sessionId == sessionId, state.response != nil, state.artifacts.isEmpty,
                  state.delivery?.status == "owed" || (state.phase == .responseCached && state.delivery == nil) else {
                throw LifecycleError.requestConflict
            }
            state.route = route
            state.updatedAt = Self.nowISO()
            try await write(state, to: path)
            return true
        }
    }

    public func markNotStarted(deliveryId: String, requestDigest: String,
                               detail: String = "bridge_admission_full_before_model_start") async throws {
        let path = stateURL(deliveryId)
        try await DurableFiles.withFileLock(path) {
            guard var state = try await loadState(path) else { throw LifecycleError.claimMissing }
            try Self.requireDigest(state, requestDigest)
            guard state.phase == .claimed, state.ownerInstanceId == ownerInstanceId,
                  state.response == nil, state.artifacts.isEmpty else { throw LifecycleError.requestConflict }
            state.phase = .notStarted
            state.detail = Self.safeDetail(detail)
            state.updatedAt = Self.nowISO()
            try await write(state, to: path)
        }
    }

    public func cacheResponse(
        _ response: ChatResponse,
        deliveryId: String,
        requestDigest: String,
        stopped: Bool = false
    ) async throws {
        let path = stateURL(deliveryId)
        try await DurableFiles.withFileLock(path) {
            guard var state = try await loadState(path) else { throw LifecycleError.claimMissing }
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
            if stopping {
                Self.stop(&state, detail: "turn_stopped")
            } else {
                state.phase = .responseCached
                state.detail = nil
            }
            state.updatedAt = Self.nowISO()
            try await write(state, to: path)
        }
    }

    public func markOutcomeUnknown(
        deliveryId: String,
        requestDigest: String,
        detail: String
    ) async throws {
        let path = stateURL(deliveryId)
        try await DurableFiles.withFileLock(path) {
            guard var state = try await loadState(path) else { throw LifecycleError.claimMissing }
            try Self.requireDigest(state, requestDigest)
            guard state.phase == .claimed else { return }
            state.phase = .outcomeUnknown
            state.ownerInstanceId = ownerInstanceId
            state.detail = Self.safeDetail(detail)
            state.updatedAt = Self.nowISO()
            try await write(state, to: path)
        }
    }

    public func reconcileInterruptedClaims() async throws -> [String] {
        let urls = try stateURLs()
        Self.pruneCache(directory: stateDirectory, keeping: urls)
        let currentLife: String?
        do { currentLife = try DataRootLife.current(in: dataRoot) }
        catch { currentLife = nil }
        var reconciled: [String] = []
        for url in urls {
            if let cached = cachedEntry(for: url, life: currentLife),
               cached.state.phase != .outcomeUnknown,
               !(cached.state.phase == .claimed && cached.state.ownerInstanceId != ownerInstanceId) {
                continue
            }
            do {
                let reconciledId: String? = try await DurableFiles.withFileLock(url) { () async throws -> String? in
                    guard var state = try await loadState(url) else {
                        Self.fileCache.withLock { $0[url.standardizedFileURL] = nil }
                        return nil
                    }
                    guard state.phase == .outcomeUnknown || state.phase == .claimed && state.ownerInstanceId != ownerInstanceId else {
                        let stamp = SnapshotTailOpLog.fileStamp(url)
                        storeCache(state, for: url, stamp: stamp, life: currentLife)
                        return nil
                    }
                    if try await recover(state, at: url) != nil { return nil }
                    state.phase = .failedBeforeAnswer
                    state.delivery = AgentBridgeCompletionDelivery(status: "failed_before_answer", surface: "", delivery: "transcript",
                        artifactCount: 0, attempts: 0, reason: state.detail)
                    state.ownerInstanceId = ownerInstanceId
                    state.detail = "failed_before_answer"
                    state.updatedAt = Self.nowISO()
                    try await write(state, to: url)
                    let stamp = SnapshotTailOpLog.fileStamp(url)
                    storeCache(state, for: url, stamp: stamp, life: currentLife)
                    return state.deliveryId
                }
                if let reconciledId { reconciled.append(reconciledId) }
            } catch LifecycleError.quarantinedReceipt {
                Self.fileCache.withLock { $0[url.standardizedFileURL] = nil }
                continue
            } catch LifecycleError.corruptReceipt {
                Self.fileCache.withLock { $0[url.standardizedFileURL] = nil }
                do {
                    try await quarantineCorruptState(at: url)
                } catch {
                    Self.logLifecycleIsolationFailure(error, url: url)
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                Self.fileCache.withLock { $0[url.standardizedFileURL] = nil }
                Self.logLifecycleIsolationFailure(error, url: url)
            }
        }
        return reconciled.sorted()
    }

    func attentionReturnState(_ batch: Attention.Batch) async throws -> Attention.BatchEnd.Status? {
        let path = stateURL(batch.deliveryID)
        return try await DurableFiles.withFileLock(path) {
            guard var state = try await loadState(path) else { return nil }
            try Self.requireDigest(state, batch.digest)
            if state.phase == .outcomeUnknown || state.phase == .claimed && state.ownerInstanceId != ownerInstanceId {
                _ = try await recover(state, at: path)
                guard let recovered = try await loadState(path) else { throw LifecycleError.claimMissing }
                state = recovered
            }
            if state.response?.terminalState == .stopped, state.phase != .stopped {
                Self.stop(&state, detail: "turn_stopped")
                try await write(state, to: path)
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
        let path = stateURL(batch.deliveryID)
        return try await DurableFiles.withFileLock(path) {
            let existing = try await loadState(path)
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
            try await write(state, to: path)
            if state.response == nil, let response = try await recoverTranscriptResponse(deliveryId: batch.deliveryID,
                requestDigest: batch.digest, sessionId: state.sessionId, runId: state.responseRunId) {
                state.response = response
                try await write(state, to: path)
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
        var rows: [(String, String, String, ChatResponse?, AgentBridgeCompletionRoute?, Bool, String?)] = []
        let open = try await ExperienceStore.at(dataRoot).openIDs()
        let urls = try stateURLs()
        Self.pruneCache(directory: stateDirectory, keeping: urls)
        let currentLife: String?
        do { currentLife = try DataRootLife.current(in: dataRoot) }
        catch { currentLife = nil }
        for path in urls {
            let state: State
            let status: String
            let routeSettled: Bool
            if let cached = cachedEntry(for: path, life: currentLife),
               !(cached.state.response?.terminalState == .stopped && cached.state.phase != .stopped) {
                guard let cachedStatus = cached.status else { continue }
                state = cached.state
                status = cachedStatus
                routeSettled = cached.routeSettled
            } else {
                let loaded: State?
                do {
                    loaded = try await DurableFiles.withFileLock(path) {
                        guard var state = try await loadState(path) else {
                            Self.fileCache.withLock { $0[path.standardizedFileURL] = nil }
                            return nil as State?
                        }
                        if state.response?.terminalState == .stopped, state.phase != .stopped {
                            Self.stop(&state, detail: "turn_stopped")
                            try await write(state, to: path)
                        }
                        let stamp = SnapshotTailOpLog.fileStamp(path)
                        storeCache(state, for: path, stamp: stamp, life: currentLife)
                        return state
                    }
                } catch LifecycleError.quarantinedReceipt {
                    Self.fileCache.withLock { $0[path.standardizedFileURL] = nil }
                    continue
                } catch {
                    Self.fileCache.withLock { $0[path.standardizedFileURL] = nil }
                    throw error
                }
                guard let loaded else { continue }
                let decision = CodexCompletionReadout(loaded)
                guard let loadedStatus = decision.status else { continue }
                state = loaded
                status = loadedStatus
                routeSettled = decision.routeSettled
            }
            let terminal = ["delivered", "let_go", "stopped"].contains(status)
            if !terminal || open.contains(state.deliveryId) { try Self.project(state, dataRoot: dataRoot, born: !terminal) }
            rows.append((state.deliveryId, state.requestDigest, status, state.response, state.route, routeSettled, state.principal))
        }
        return rows
    }

    func stateURL(_ deliveryId: String) -> URL {
        stateDirectory.appendingPathComponent(
            "\(CausalTransitionEvidence.opaqueIdentity(deliveryId)).json"
        )
    }

    func loadState(_ url: URL) async throws -> State? {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
        guard var state = try? JSONDecoder().decode(State.self, from: data),
              state.schema == State.schema,
              stateURL(state.deliveryId).lastPathComponent == url.lastPathComponent else {
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               object["schema"] as? String == "codex-completion-lifecycle.corrupt.v1" { throw LifecycleError.quarantinedReceipt }
            throw LifecycleError.corruptReceipt
        }
        if try !DataRootLife.isCurrent(state.lifeID, in: dataRoot),
           !["delivered", "let_go"].contains(CodexCompletionReadout(state).status ?? "") {
            state.phase = .stopped
            state.detail = DataRootLife.stoppedReason
            state.delivery = AgentBridgeCompletionDelivery(status: "stopped", surface: state.route?.surface ?? "",
                delivery: state.delivery?.delivery ?? "", artifactCount: state.delivery?.artifactCount ?? 0,
                attempts: state.delivery?.attempts ?? 0, reason: DataRootLife.stoppedReason)
        }
        return state
    }

    func write(_ state: State, to url: URL) async throws {
        guard state.schema == State.schema,
              stateURL(state.deliveryId).lastPathComponent == url.lastPathComponent else {
            throw LifecycleError.corruptReceipt
        }
        let value = try JSONValue.parse(JSONEncoder().encode(state))
        try await DurableFiles.writeJSON(value, to: url)
        Self.fileCache.withLock { $0[url.standardizedFileURL] = nil }
        try Self.project(state, dataRoot: dataRoot)
    }

    private static func pruneCache(directory: URL, keeping urls: [URL]) {
        let dirKey = directory.standardizedFileURL
        let keep = Set(urls.map(\.standardizedFileURL))
        fileCache.withLock { cache in
            cache = cache.filter { key, entry in
                entry.directory != dirKey || keep.contains(key)
            }
        }
    }

    private func cachedEntry(for url: URL, life: String?) -> CachedFile? {
        guard let life,
              let stamp = SnapshotTailOpLog.fileStamp(url),
              stamp != .absent else { return nil }
        let key = url.standardizedFileURL
        return Self.fileCache.withLock { cache in
            guard let entry = cache[key],
                  entry.life == life,
                  entry.stamp == stamp else { return nil }
            return entry
        }
    }

    private func storeCache(_ state: State, for url: URL, stamp: SnapshotTailOpLog.FileStamp?, life: String?) {
        guard let life, let stamp, stamp != .absent else { return }
        let decision = CodexCompletionReadout(state)
        let entry = CachedFile(
            directory: stateDirectory.standardizedFileURL,
            stamp: stamp,
            life: life,
            state: state,
            status: decision.status,
            routeSettled: decision.routeSettled
        )
        let key = url.standardizedFileURL
        Self.fileCache.withLock { $0[key] = entry }
    }

    private static func project(_ state: State, dataRoot: URL, born: Bool = true) throws {
        let status = try CodexCompletionReadout(state).reading(life: DataRootLife.current(in: dataRoot)).status
        guard let status, state.response != nil || ["failed_before_answer", "let_go", "delivered", "stopped"].contains(status) else { return }
        let phase: Owed.Phase = switch status {
        case "delivered": .accepted
        case "let_go", "stopped": .letGo(.abandoned)
        default: .owed
        }
        let who = state.principal.map { "agent:" + $0 }
            ?? state.route.map { "route:" + $0.surface } ?? "route:unknown"
        var evidence = [Experience.Ref(source: "codex-completion-lifecycle", id: state.deliveryId)]
        evidence.append(.init(source: "run", id: state.response?.runId ?? state.responseRunId))
        Owed.record(dataRoot, id: state.deliveryId, kind: .message, key: "deliver", to: who, phase: phase, evidence: evidence, born: born
            && status != "stopped")
    }

    static func requireDigest(_ state: State, _ digest: String) throws {
        guard state.requestDigest == digest else { throw LifecycleError.requestConflict }
    }


    private func stateURLs() throws -> [URL] {
        let directory = stateDirectory
        return try Self.stateListings.value(for: directory, stamps: { [SnapshotTailOpLog.fileStamp(directory)] }) {
            guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ).filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    func compactOldTerminalResponses() async throws {
        var terminal: [(URL, State)] = []
        for url in try stateURLs() {
            do {
                guard let state = try await loadState(url),
                      state.phase == .settled,
                      state.delivery?.status == "completed",
                      state.response != nil else { continue }
                terminal.append((url, state))
            } catch LifecycleError.corruptReceipt, LifecycleError.quarantinedReceipt {
                continue
            }
        }
        if terminal.count > Self.retainedTerminalResponses {
            let excess = terminal.sorted { $0.1.updatedAt < $1.1.updatedAt }
                .prefix(terminal.count - Self.retainedTerminalResponses)
            for (url, old) in excess {
                try await DurableFiles.withFileLock(url) {
                    guard var current = try await loadState(url),
                          current.phase == .settled,
                          current.delivery?.status == "completed",
                          current.updatedAt == old.updatedAt else { return }
                    current.response = nil
                    try await write(current, to: url)
                }
            }
        }
    }

    private nonisolated static func logLifecycleIsolationFailure(_ error: Error, url: URL) {
        let line = "[ReplyCompletionLedger] isolated \(url.lastPathComponent): \(error)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    private func recover(_ state: State, at path: URL,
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
            try await write(state, to: path)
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

    private func quarantineCorruptState(at url: URL) async throws {
        try await DurableFiles.withFileLock(url) {
            do { _ = try await loadState(url); return }
            catch LifecycleError.corruptReceipt { }
            catch LifecycleError.quarantinedReceipt { return }
            let quarantineDirectory = stateDirectory.appendingPathComponent(
                "quarantine", isDirectory: true
            )
            try FileManager.default.createDirectory(at: quarantineDirectory, withIntermediateDirectories: true)
            let quarantineURL = quarantineDirectory.appendingPathComponent(
                "\(url.lastPathComponent).\(UUID().uuidString).corrupt"
            )
            try FileManager.default.copyItem(at: url, to: quarantineURL)
            try await DurableFiles.writeJSON(.object([
                "schema": .string("codex-completion-lifecycle.corrupt.v1"),
                "quarantinedAt": .string(Self.nowISO()),
                "quarantineFile": .string(quarantineURL.lastPathComponent),
            ]), to: url)
            Self.fileCache.withLock { $0[url.standardizedFileURL] = nil }
        }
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

extension CodexCompletionReadout {
    init(_ state: ReplyCompletionLedger.State) {
        self.init(deliveryId: state.deliveryId, lifeID: state.lifeID, principal: state.principal, source: state.source,
            updatedAt: state.updatedAt, phase: state.phase.rawValue,
            response: state.response.map { ($0.runId, $0.sessionId, $0.output, ($0.attachments ?? []).map(\.id)) }, responseRunId: state.responseRunId,
            sessionId: state.sessionId, delivery: state.delivery.map { ($0.status, $0.delivery) },
            artifacts: state.artifacts.mapValues { $0.phase.rawValue })
    }
}
