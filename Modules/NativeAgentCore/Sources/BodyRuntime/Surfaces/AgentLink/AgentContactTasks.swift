import Synchronization
import Foundation
import NativeAgentShared
import MacNerves
import ProviderRouting
import NativeAgentCore
import PersistenceCore
import SenseCore
import CoreFoundation
// Blueprint: | `AgentContactTasks.swift` | Contact task ownership, replay admission, workers, subscriptions and terminal settlement. |

public actor AgentContactTasks {
    typealias Runner = @Sendable (AgentContactTurn, @escaping @Sendable (AgentContactProgress) async -> Void) async throws -> AgentContactOutcome
    final class TaskWait {
        let done = ScopedWaiter()
        var result: Result<AgentContactTask, Error>?
    }
    struct Record {
        var task: AgentContactTask
        var worker: Task<Void, Never>?
        var cancelling = false
        var rawTool = false
        var draftCoverage = RangeSet<Int>()
        var subscribers: [UUID: AsyncStream<AgentContactEvent>.Continuation] = [:]
        var waiters: [UUID: TaskWait] = [:]
    }
    let runner: Runner
    let claims: AgentPeerReplayClaimStore
    let dataRoot: URL
    var records: [String: Record] = [:]
    var order: [String] = []
    var pushConfigs: [String: [String: AgentContactPushConfig]] = [:]
    var pushDeliveries: [String: (generation: UUID, worker: Task<Void, Never>)] = [:]
    let capacity: Int
    let inbox: ApprovalInbox
    var approvalObservation: Task<Void, Never>?
    var receiptObservation: AgentContactReceiptObservation?
    var approvalRefresh: Task<Void, Never>?
    var approvalRefreshPending = false
    var lifecycle = UUID()
    var bridgeRevision: UInt64 = 0
    var accepting = true
    nonisolated let bridgeAdmission = AgentContactBridgeAdmission()
    var bridgeIsActive: Bool { accepting && bridgeAdmission.isActive }
    var terminalPayloadWrites = 32
    var launchRecovered = false
    var restoredInput: [String: AgentContactTurn] = [:]
    var resuming: Set<String> = []
    static let recovering = "Recovering after the restart"
    init(dataRoot: URL, capacity: Int = 128, runner: @escaping Runner) {
        self.dataRoot = dataRoot
        self.claims = AgentPeerReplayClaimStore(dataRoot: dataRoot)
        self.capacity = capacity
        self.runner = runner
        self.inbox = ApprovalInbox(root: dataRoot)
    }
    deinit {
        approvalObservation?.cancel()
        approvalRefresh?.cancel()
        receiptObservation?.cancel()
        for delivery in pushDeliveries.values { delivery.worker.cancel() }
    }

    public func send(_ send: NativeAgentA2AWire.Send, principal: AgentBridgePrincipal, digest: String,
        protocolName: String = "a2a") async throws -> AgentContactTask {
        try await self.send(send, principal: principal, digest: digest, protocolName: protocolName, naming: nil)
    }

    func send(_ send: NativeAgentA2AWire.Send, principal: AgentBridgePrincipal, digest: String, protocolName: String,
              naming: (conversation: String, name: String)?, reportedThread: UUID? = nil) async throws -> AgentContactTask {
        let pushConfig: AgentContactPushConfig?
        if let value = send.pushConfig { pushConfig = try await AgentContactPushConfig.parse(value, taskID: send.taskID) }
        else { pushConfig = nil }
        await observeApprovals()
        try Task.checkCancellation()
        guard bridgeIsActive else { throw CancellationError() }
        let key = AgentPeerReplayClaimStore.key(principal: principal.id, protocolName: protocolName, messageID: send.clientMessageID)
        let admission = try await claimAdmission(key, digest: digest) { claimed -> (task: AgentContactTask?, replayID: String?) in
            switch claimed {
            case .replay:
                guard let id = claimed.cachedReceipt?["taskID"] as? String else {
                    throw AgentContactFailure(code: -32603, message: "Earlier work has no retained task details. Do not send it again automatically.")
                }
                return (nil, id)
            case .conflict: throw AgentContactFailure(code: -32602, message: "That message ID was already used for different content")
            case .inFlight: throw AgentContactFailure(code: -32004, message: "That message is already being accepted")
            case .stopped: throw AgentContactFailure(code: -32004, message: "That message is stopped (restored). Start a new task in the conversation.")
            case .claimed: break
            }
            try Task.checkCancellation()
            if let continued = send.continuedTask {
                let existing = try get(continued, owner: principal.id)
                guard !existing.state.terminal else { throw AgentContactFailure(code: -32004,
                    message: "This task has ended. Start a new task in the conversation.") }
                throw AgentContactFailure(code: -32004, message: "This task is still working or waiting for the user's permission card")
            } else {
                guard records[send.taskID] == nil else {
                    throw AgentContactFailure(code: -32602, message: "This request already has retained task evidence. Read its result; do not resend.")
                }
                if records.count >= capacity {
                    guard let oldest = order.first(where: { records[$0]?.task.state.terminal == true }) else {
                        throw AgentContactFailure(code: -32004, message: "Too much work is active. Try again later.")
                    }
                    records.removeValue(forKey: oldest); order.removeAll { $0 == oldest }
                    pushConfigs.removeValue(forKey: oldest)
                }
                var created = AgentContactTask(id: send.taskID, context: send.context, owner: principal.id,
                                               acceptedOutputModes: send.acceptedOutputModes)
                created.lifeID = try DataRootLife.current(in: dataRoot)
                created.job = send.job
                created.replyTo = send.replyTo
                if let pushConfig {
                    try Task.checkCancellation()
                    try pushConfig.keep()
                    created.callbacks = [pushConfig.id: pushConfig.callback]
                }
                try Task.checkCancellation()
                try retain(created)
                return (created, nil)
            }
        }
        if let id = admission.replayID { return try await queued(id, owner: principal.id) }
        guard var task = admission.task else { throw AgentContactFailure.missing }
        order.append(task.id)
        records[task.id] = Record(task: task)
        if let pushConfig { pushConfigs[task.id] = [pushConfig.id: pushConfig] }
        notifyPush(task)
        if let detail = claims.recordReceipt(key: key, digest: digest, receipt: ["taskID": task.id]) {
            task.detail = detail
            try retain(task)
            records[task.id]?.task = task
        }
        let acceptedTask = task
        if let naming {
            do {
                guard let peer = principal.peerID, let contact = try AgentPeerStore(dataRoot: dataRoot).list().first(where: { $0.id == peer }) else {
                    throw AgentConversationStore.Failure(message: "Only a saved contact can take a name. Nothing was named.")
                }
                try AgentConversationStore(dataRoot: dataRoot).take(naming.name, conversation: naming.conversation, contact: contact)
            } catch {
                let detail = NativeAgentSecretRedactor.redactText(error.localizedDescription)
                await settle { await self.finish(acceptedTask.id, outcome: .init(state: .failed, parts: [], detail: detail)) }
                throw AgentContactFailure(code: -32603, message: detail)
            }
        }
        let roster = try? AgentPeerStore(dataRoot: dataRoot).readIfPresent()
        let identity = roster.map { AgentContactIdentity(contacts: $0.peers) }
        var reportedCodexThread: UUID?
        if protocolName == "mcp", let reportedThread, let roster, let id = principal.peerID, principal.id == id,
           let sender = roster.peers.first(where: { $0.id == id }),
           sender.credentialKey == AgentPeerContact.credentialKey(for: id),
           let key = sender.recipeID(recipes: roster.recipes),
           sender.sessionCapabilities(host: roster.recipes.hostsByID[key]).contains("codex.sessions") {
            reportedCodexThread = reportedThread
        }
        let (saved, mark) = AsyncStream<Void>.makeStream()
        let turn = AgentContactTurn(taskID: acceptedTask.id, context: acceptedTask.context, requestID: send.request,
                                    principal: principal, parts: send.parts,
                                    attribution: .contact(credential: principal.peerID, via: protocolName,
                                        conversationID: acceptedTask.context, replyTo: acceptedTask.replyTo,
                                        identity: identity, reportedCodexThread: reportedCodexThread),
                                    bindRun: { session, run in
                                        try await self.bindRun(acceptedTask.id, session: session, run: run, awaitingInputCommit: true)
                                    },
                                    inputCommitted: {
                                        await self.didCommitInput(acceptedTask.id)
                                        mark.finish()
                                    },
                                    job: acceptedTask.job, replyTo: acceptedTask.replyTo)
        let runner = self.runner
        let worker = startWorker(acceptedTask.id) {
            try await runner(turn) { progress in await self.progress(acceptedTask.id, progress) }
        }
        Task { await worker.value; mark.finish() }
        for await _ in saved {}
        let queuedTask = try await queued(acceptedTask.id, owner: principal.id)
        if protocolName == "mcp", let peerID = principal.peerID, send.parts.count == 1,
           case .text(let text) = send.parts[0],
           text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(AgentHostDirectory.probeToken + ":") {
            AgentPeerStore(dataRoot: dataRoot).recordProof(peerID: peerID, inbound: true, message: text)
        }
        return queuedTask
    }
    private func queued(_ id: String, owner: String) async throws -> AgentContactTask {
        let task = try get(id, owner: owner)
        if task.answeredHeldSend != nil { return task }
        if task.canonicalRunID != nil, task.awaitingInputCommit != true { return task }
        if records[id]?.worker != nil {
            throw AgentContactFailure(code: -32004, message: "That message is already being accepted")
        }
        if let session = task.canonicalSession, let run = task.canonicalRunID,
           try await CodexCompletionTranscriptEvidence.savedTurnInputs(dataRoot: dataRoot, sessionId: session).contains(where: { $0.runId == run }) {
            return task
        }
        throw AgentContactFailure(code: -32603, message: task.detail ?? "The message could not be saved. Do not resend automatically.")
    }
    private func didCommitInput(_ id: String) {
        records[id]?.task.awaitingInputCommit = nil
    }

    func claimAdmission<Value>(_ key: String, digest: String, _ admit: (AgentPeerReplayClaimStore.Outcome) throws -> Value) async throws -> Value {
        let claims = claims
        let admissionID = UUID()
        var ownsClaim = true
        do {
            let outcome = try claims.claim(key: key, digest: digest, admissionID: admissionID)
            ownsClaim = outcome == .claimed
            return try admit(outcome)
        } catch {
            if ownsClaim, let detail = await settle({ claims.release(key: key, admissionID: admissionID) }) {
                throw AgentContactFailure(code: -32603, message: detail)
            }
            throw error
        }
    }
    @discardableResult
    func startWorker(_ id: String, onSettled: (@Sendable () async -> Void)? = nil,
                     operation: @escaping @Sendable () async throws -> AgentContactOutcome?) -> Task<Void, Never> {
        let worker = Task {
            let outcome: AgentContactOutcome
            do {
                try Task.checkCancellation()
                let produced = try await operation()
                if Task.isCancelled { records[id]?.cancelling = true }
                if let produced { outcome = produced }
                else {
                    if let record = records[id], let recovered = try canonicalReply(record.task) {
                        records[id]?.task.approvalIDs = recovered.approvals
                        records[id]?.task.detail = recovered.outcome.detail
                        outcome = recovered.outcome
                    } else {
                        outcome = .init(state: .working, parts: [],
                            detail: "The resumed turn has no saved terminal observation. Inspect its exact retained run; do not resend automatically.")
                    }
                }
            } catch is CancellationError where interruptedForRestart(id) {
                return
            } catch is CancellationError {
                outcome = .init(state: .canceled, parts: [])
            } catch {
                let failure = ProviderFailure.report(error)
                outcome = .init(state: .failed, parts: [],
                    detail: (failure?.errorDescription ?? (error as? AgentContactFailure)?.message ?? error.localizedDescription)
                        + " Do not resend automatically.", failure: failure)
            }
            await settle {
                await self.finish(id, outcome: outcome)
                await onSettled?()
            }
        }
        records[id]?.worker = worker
        return worker
    }
    private func interruptedForRestart(_ id: String) -> Bool {
        guard let record = records[id], !record.cancelling,
              let session = record.task.canonicalSession, let run = record.task.canonicalRunID else { return false }
        return ChatCancelFlag.interruptedForRestart(dataRoot: dataRoot, sessionId: session, runId: run)
    }
    public func resume(_ route: AgentBridgeCompletionRoute, runID: String,
                       operation: @escaping @Sendable () async throws -> Void) async throws {
        if route.threadId == nil, route.correlationId == nil { try await operation(); return }
        let task = try callerResultTarget(route)
        guard route.sessionId != nil, task.canonicalRunID == runID else { throw AgentContactFailure.missing }
        if task.state.terminal { return }
        guard records[task.id]?.worker == nil else {
            throw AgentContactFailure(code: -32004, message: "This task is still working or waiting for the user's permission card")
        }
        let worker = startWorker(task.id) {
            try await operation()
            return nil
        }
        await withTaskCancellationHandler {
            await worker.value
        } onCancel: { worker.cancel() }
    }
    public func beginTool(context: String, request: String, principal: AgentBridgePrincipal,
                          digest: String) async throws -> (task: AgentContactTask, execute: Bool) {
        guard bridgeIsActive else { throw CancellationError() }
        let id = "na3.\(context).\(request)"
        guard NativeAgentA2AWire.locator(id) != nil else { throw AgentContactFailure.missing }
        let key = AgentPeerReplayClaimStore.key(principal: principal.id, protocolName: "tool", messageID: id)
        let admission = try await claimAdmission(key, digest: digest) { claim -> (task: AgentContactTask, execute: Bool) in
            switch claim {
            case .replay: return (try get(id, owner: principal.id), false)
            case .claimed: break
            default: throw AgentContactFailure(code: -32004,
                message: "This request is already active or was used for different content. Read its retained result; do not resend.")
            }
            guard records[id] == nil,
                  try retainedTasks(id: id, owner: principal.id).isEmpty else {
                throw AgentContactFailure(code: -32602, message: "That request already has retained task evidence. Read its result; do not resend.")
            }
            if records.count >= capacity {
                guard let oldest = order.first(where: { records[$0]?.task.state.terminal == true }) else {
                    throw AgentContactFailure(code: -32004, message: "Too much work is active. Try again later.")
                }
                records.removeValue(forKey: oldest); order.removeAll { $0 == oldest }
                pushConfigs.removeValue(forKey: oldest)
            }
            var task = AgentContactTask(id: id, context: context, owner: principal.id)
            task.lifeID = try DataRootLife.current(in: dataRoot)
            task.state = .working
            task.canonicalSession = principal.storedConversation(context)
            try retain(task)
            return (task, true)
        }
        guard admission.execute else { return admission }
        var task = admission.task
        records[id] = Record(task: task, rawTool: true)
        order.append(id)
        if let detail = claims.recordReceipt(key: key, digest: digest, receipt: ["taskID": id]) {
            task.detail = detail
            try retain(task)
            records[id]?.task = task
        }
        return (task, true)
    }
    func finishTool(_ id: String, owner: String, result: JSONValue, execution: ChatToolOutcome.ExactResultClass) throws {
        var task = try get(id, owner: owner)
        guard !task.state.terminal, task.toolResult == nil else { return }
        task.toolResult = result
        task.toolExecutionResultClass = execution
        task.text = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        task.state = execution.isFailure ? .failed : .completed
        task.updated = Date()
        try retain(task)
        records[id]?.task = task
    }

    public func subscribe(_ id: String, owner: String) throws -> AsyncStream<AgentContactEvent> {
        guard bridgeIsActive else { throw CancellationError() }
        let task = try get(id, owner: owner)
        let subscriberID = UUID()
        let pair = AsyncStream<AgentContactEvent>.makeStream(bufferingPolicy: .bufferingOldest(128))
        pair.continuation.yield(.snapshot(task))
        if task.state.terminal || (task.state == .inputRequired && records[id]?.worker == nil) {
            pair.continuation.finish()
        } else {
            guard (records[id]?.subscribers.count ?? 0) < 16 else {
                throw AgentContactFailure(code: -32004, message: "Too many open reply streams")
            }
            records[id]?.subscribers[subscriberID] = pair.continuation
            pair.continuation.onTermination = { _ in Task { await self.unsubscribe(id, subscriberID) } }
        }
        return pair.stream
    }
    func list(owner: String, parameters: JSONValue) throws -> JSONValue {
        guard let params = parameters.foundationObject as? [String: Any] else {
            throw AgentContactFailure(code: -32602, message: "Object params required")
        }
        func invalid(_ field: String) -> AgentContactFailure { .init(code: -32602, message: "Invalid \(field)") }
        let pageSize: Int
        if let raw = params["pageSize"] {
            guard NativeAgentA2AWire.validHistoryLength(raw), let n = raw as? NSNumber,
                  (1...100).contains(n.intValue) else { throw invalid("pageSize") }
            pageSize = n.intValue
        } else { pageSize = 50 }
        if let history = params["historyLength"], !NativeAgentA2AWire.validHistoryLength(history) { throw invalid("historyLength") }
        for field in ["contextId", "status", "pageToken", "statusTimestampAfter"] {
            if let raw = params[field], !(raw is String) { throw invalid(field) }
        }
        let context = params["contextId"] as? String
        let state: String?
        if let raw = params["status"] as? String {
            let parsed: String
            do { parsed = try AgentA2AWire.canonicalState(raw, version: "1.0") }
            catch { throw invalid("status") }
            guard parsed != "unknown" else { throw invalid("status") }
            state = parsed
        } else { state = nil }
        let after: Date?
        if let raw = params["statusTimestampAfter"] as? String {
            guard let date = NativeTimestampFormat.parseISO8601FractionalFirst(raw) else { throw invalid("statusTimestampAfter") }
            after = date
        } else { after = nil }
        var includeArtifacts = false
        if let raw = params["includeArtifacts"] {
            guard let n = raw as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw invalid("includeArtifacts") }
            includeArtifacts = n.boolValue
        }
        var filters = params
        filters.removeValue(forKey: "pageToken")
        filters["owner"] = owner
        let fingerprint = SHA256Hex.of(try JSONSerialization.data(withJSONObject: filters, options: [.sortedKeys]))
        var cursor: (Date, String)?
        if let token = params["pageToken"] as? String, !token.isEmpty {
            guard token.utf8.count <= 2048, let bytes = Data(base64Encoded: token),
                  let fields = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  fields["filter"] as? String == fingerprint,
                  let time = fields["updated"] as? Double, time.isFinite,
                  let id = fields["id"] as? String, NativeAgentA2AWire.locator(id) != nil else { throw invalid("pageToken") }
            cursor = (Date(timeIntervalSinceReferenceDate: time), id)
        }
        let life = try DataRootLife.current(in: dataRoot)
        var matches: [TaskListHeader] = []
        for retained in try retainedTaskHeaders(owner: owner, currentLife: life) {
            var task = retained
            if let live = records[retained.id]?.task, live.owner == owner {
                task = TaskListHeader(id: live.id, context: live.context, state: live.state, updated: live.updated)
            }
            if let context, task.context != context { continue }
            if let state, task.state.a2aState != state { continue }
            if let after, task.updated < after { continue }
            matches.append(task)
        }
        matches.sort {
            if $0.updated == $1.updated { return $0.id < $1.id }
            return $0.updated > $1.updated
        }
        let remaining = matches.filter { task in
            guard let cursor else { return true }
            return task.updated < cursor.0 || (task.updated == cursor.0 && task.id > cursor.1)
        }
        let page = Array(remaining.prefix(pageSize))
        var next = ""
        if remaining.count > page.count, let last = page.last {
            next = try JSONSerialization.data(withJSONObject: ["filter": fingerprint, "updated": last.updated.timeIntervalSinceReferenceDate,
                "id": last.id], options: [.sortedKeys]).base64EncodedString()
        }
        let tasks = try page.map { entry in
            var task: AgentContactTask
            if let live = records[entry.id]?.task, live.owner == owner { task = live }
            else {
                guard let retained = try retainedTasks(id: entry.id, owner: owner).first else { throw AgentContactFailure.missing }
                task = retained
                task.projectRestoredState(currentLife: life)
            }
            var projected = try NativeAgentA2AWire.project(task, version: "1.0")
            if !includeArtifacts { projected.removeValue(forKey: "artifacts") }
            else if projected["artifacts"] == nil { projected["artifacts"] = [[String: Any]]() }
            return projected
        }
        let response: [String: Any] = ["tasks": tasks, "nextPageToken": next, "pageSize": pageSize, "totalSize": matches.count]
        return JSONValue(fromFoundation: response)
    }
    private func unsubscribe(_ task: String, _ subscriber: UUID) { records[task]?.subscribers.removeValue(forKey: subscriber) }
    func settled(_ id: String, owner: String) async throws -> AgentContactTask {
        try Task.checkCancellation()
        guard bridgeIsActive else { throw CancellationError() }
        let task = try get(id, owner: owner)
        if records[id]?.worker == nil { return task }
        let waiter = UUID()
        let response = TaskWait()
        records[id]?.waiters[waiter] = response
        await response.done.park()
        records[id]?.waiters.removeValue(forKey: waiter)
        guard let result = response.result else { throw CancellationError() }
        return try result.get()
    }
    func cancel(_ id: String, owner: String) async throws -> AgentContactTask {
        let task = try get(id, owner: owner)
        guard !task.state.terminal else { throw AgentContactFailure(code: -32002, message: "This task has already ended") }
        if records[id]?.rawTool == true {
            throw AgentContactFailure(code: -32002, message: "This tool call is still running and cannot be canceled through this task")
        }
        if records[id]?.worker == nil, records[id]?.task.approvalIDs?.isEmpty == false {
            throw AgentContactFailure(code: -32002, message: "A permission card is waiting. The user must dismiss it before this work can be stopped.")
        }
        records[id]?.cancelling = true
        if let worker = records[id]?.worker {
            worker.cancel()
            await worker.value
        } else { finish(id, outcome: .init(state: .canceled, parts: [])) }
        return try get(id, owner: owner)
    }
    func progress(_ id: String, _ progress: AgentContactProgress) {
        guard var record = records[id], !record.task.state.terminal, !record.cancelling else { return }
        record.task.updated = Date()
        let event: AgentContactEvent
        switch progress {
        case .approval(let approvalID):
            record.task.approvalIDs = (record.task.approvalIDs ?? []).union([approvalID])
            do { try retain(record.task) }
            catch {
                record.worker?.cancel()
                record.task.detail = "The permission card state could not be saved"
            }
            records[id] = record
            return
        case .working:
            record.task.state = .working
            record.task.detail = nil
            event = .status(record.task, final: false)
        case .waiting:
            record.task.state = .inputRequired
            record.task.detail = "Waiting for the user to answer the permission card"
            event = .status(record.task, final: false)
        case .text(let delta):
            guard record.task.text.utf8.count + delta.utf8.count <= 1_048_576 else { return }
            let append = !record.task.text.isEmpty
            record.task.text += delta
            event = .artifact(task: record.task, artifactID: id + "-reply", parts: [.text(delta)], append: append, last: false)
        }
        let previousState = records[id]?.task.state
        records[id] = record
        if previousState != record.task.state { notifyPush(record.task) }
        broadcast(id, event)
    }
    func finish(_ id: String, outcome: AgentContactOutcome) {
        guard var record = records[id], record.task.needsReplyRecovery else { return }
        let acceptedOutputModes = record.task.acceptedOutputModes ?? ["*/*"]
        var parts = outcome.parts.compactMap { $0.accepted(in: acceptedOutputModes) }
        var recovery = outcome.replyRecovery
        var executionState = outcome.state
        var detail = outcome.detail
        var toolResult = outcome.toolResult
        if (outcome.state == .failed || outcome.state == .canceled || record.cancelling), parts.isEmpty {
            do {
                if let recovered = try canonicalReply(record.task) {
                    parts = recovered.outcome.parts.compactMap { $0.accepted(in: acceptedOutputModes) }
                    recovery = recovered.outcome.replyRecovery
                    if let result = recovered.outcome.toolResult { toolResult = result }
                    if outcome.state == .failed || recovered.outcome.toolResult?.objectValue?["silence"]?.stringValue != nil {
                        executionState = recovered.outcome.state
                        detail = recovered.outcome.detail
                    }
                }
            } catch {
                recovery = AgentContactReplyRecovery(source: record.task.canonicalSession.map { "chat/messages/\($0).jsonl" } ?? id,
                    detail: """
                        The produced reply could not be read: \(error.localizedDescription). Repair its retained transcript and read this task \
                        again; do not resend the work.
                        """)
            }
        }
        let silent = executionState == .completed && toolResult?.objectValue?["silence"]?.stringValue != nil
        if !silent && (outcome.state == .failed || outcome.state == .canceled || record.cancelling) {
            if !parts.contains(where: { if case .text(let text) = $0 { return !text.isEmpty }; return false }),
               !record.task.text.isEmpty,
               let draft = AgentContactPart.text(record.task.text).accepted(in: acceptedOutputModes) {
                parts.removeAll { if case .text = $0 { return true }; return false }
                parts.insert(draft, at: 0)
            }
        }
        let answeredHeldSend = executionState == .completed && record.task.canonicalRunID == nil && record.task.replyTo != nil
        if !record.task.state.terminal { record.task.state = record.cancelling && !silent && !answeredHeldSend ? .canceled : executionState }
        record.task.detail = executionState == .completed ? detail : detail ?? record.task.detail
        record.task.failure = executionState == .completed ? nil : outcome.failure
        record.task.replyRecovery = recovery
        if let toolResult { record.task.toolResult = toolResult }
        record.task.updated = Date()
        record.task.parts = parts
        let text = parts.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined(separator: "\n")
        if !record.draftCoverage.isEmpty {
            let unchanged = Self.matchingPrefixBytes(record.task.text.utf8, text.utf8)
            record.draftCoverage.formIntersection(RangeSet(0..<unchanged))
        }
        record.task.text = text
        record.worker = nil
        if let session = record.task.canonicalSession, let run = record.task.canonicalRunID {
            Task { await TurnAdmission.shared.withdraw(sessionID: session, runID: run) }
        }
        do { try retain(record.task) }
        catch {
            record.task.replyRecovery = AgentContactReplyRecovery(source: dataRoot.appendingPathComponent("agents/a2a-receipts/outcomes.sqlite").path,
                detail: """
                    The reply settlement could not be saved: \(error.localizedDescription). Repair the receipt store and read this task again; do \
                    not resend the work.
                    """)
        }
        if record.task.state.terminal, !record.draftCoverage.isEmpty,
           let session = record.task.canonicalSession, let run = record.task.canonicalRunID {
            ContactReplyReads.record(dataRoot: dataRoot, session: session, request: id, run: run,
                                     text: text, delivered: record.draftCoverage)
            record.draftCoverage = RangeSet()
        }
        records[id] = record
        for artifact in record.task.replyArtifacts(parts) {
            broadcast(id, .artifact(task: record.task, artifactID: artifact.id, parts: artifact.parts, append: false, last: true))
        }
        notifyPush(record.task)
        broadcast(id, .status(record.task, final: true))
        let subscribers = records[id]?.subscribers.values.map { $0 } ?? []
        let waiters = records[id]?.waiters.values.map { $0 } ?? []
        records[id]?.subscribers.removeAll(); records[id]?.waiters.removeAll()
        subscribers.forEach { $0.finish() }
        waiters.forEach {
            $0.result = .success(record.task)
            $0.done.resume()
        }
        if record.task.state == .inputRequired {
            scheduleApprovalRefresh()
        }
    }
    func broadcast(_ id: String, _ event: AgentContactEvent) {
        guard let subscribers = records[id]?.subscribers else { return }
        for (key, continuation) in subscribers {
            if case .dropped = continuation.yield(event) {
                continuation.finish(); records[id]?.subscribers.removeValue(forKey: key)
            }
        }
    }
}
final class AgentContactBridgeAdmission: Sendable {
    private let state = Mutex((revision: UInt64(0), active: true))
    var isActive: Bool { state.withLock { $0.active } }
    func set(_ active: Bool, revision: UInt64) {
        state.withLock {
            guard revision > $0.revision else { return }
            $0.revision = revision
            $0.active = active
        }
    }
}
