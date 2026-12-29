import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import MindCore
import MacNerves
import ProviderRouting
// Blueprint: | `TurnContinuationRuntime.swift` | Resume interrupted turns, return Desk waits and settle replies |

public struct TurnContinuationRuntime: Sendable {
    struct CardFollowUpUnfinished: LocalizedError {
        let errorDescription: String?
        var stopped = false
    }

    private let dataRoot: URL
    private let engine: NativeAgentEngine
    private let telegramApprovalFiler: @Sendable () -> (any ApprovalFiler)?
    private let makeSender: @Sendable (Bool, @escaping @Sendable (TelegramConfig, Int) -> Bool) -> any AgentBridgeCompletionSending

    public init(dataRoot: URL, engine: NativeAgentEngine, telegramApprovalFiler: @escaping @Sendable () -> (any ApprovalFiler)? = { nil },
                makeSender: @escaping @Sendable (Bool, @escaping @Sendable (TelegramConfig, Int) -> Bool) -> any AgentBridgeCompletionSending) {
        self.dataRoot = dataRoot
        self.engine = engine
        self.telegramApprovalFiler = telegramApprovalFiler
        self.makeSender = makeSender
    }

    public func resumeRecoveredTurn(_ checkpoint: TurnCheckpoint, userAuthorized: Bool,
        resumeMacTurn: @Sendable (TurnCheckpoint, TurnContinuationRuntime) async throws -> Void) async throws {
        if checkpoint.stoppedReason != nil, try Attention.requiresSettlement(checkpoint, dataRoot: dataRoot) {
            return try await settle {
                let taint = PeerDataTaint(dataRoot: dataRoot, restoring: checkpoint.peerSources ?? ["unrecorded"])
                let turn = Turn(dataRoot: dataRoot, id: checkpoint.turnId, run: checkpoint.runId, session: checkpoint.sessionId)
                    .with(\.peerSteering, taint)
                let saved = try await TurnTracePersistLane(dataRootOverride: dataRoot)
                    .terminalEvidence(forTurn: checkpoint.turnId, acceptedAt: checkpoint.acceptedAt)
                guard saved.hasTerminal else { throw PersistenceCoreError.ioFailure("The stopped checkpoint has no terminal.") }
                try await MindStream.finishThoughts(readBy: turn, checkpoint: checkpoint, ending: .init(state: .stopped), cognition: nil)
                guard checkpoint.canRetire(confirmingProse: saved.confirmsCheckpointProse) else {
                    throw PersistenceCoreError.ioFailure("The stopped checkpoint still holds unsaved prose.")
                }
                try checkpoint.remove(dataRoot: dataRoot)
            }
        }
        if checkpoint.sessionId == "worker-" + checkpoint.runId {
            try await ExperienceStore.at(dataRoot).append([.letGo(key: "answer", reason: .abandoned)], to: checkpoint.runId, durable: true)
            try checkpoint.remove(dataRoot: dataRoot)
            return
        }
        if checkpoint.capabilityProfile == "mac", checkpoint.surface == "chat", checkpoint.helperDefinition == nil {
            try await resumeMacTurn(checkpoint, self)
        } else if checkpoint.surface == "bot" {
            try await resumeTurn(checkpoint, turn: nil, userAuthorized: userAuthorized)
        } else {
            let turn = Turn(dataRoot: dataRoot, id: checkpoint.turnId, run: checkpoint.runId, session: checkpoint.sessionId)
            try await TurnAdmission.withStopRegistration(turn: turn, sessionID: checkpoint.sessionId) { held in
                try await resumeTurn(checkpoint, turn: held, userAuthorized: userAuthorized)
            }
        }
    }

    private static let mirrorDoors = ["chat": "Mac", "ios": "iPhone", "slack": "Slack"]

    private static func mirrorLifecycle(dataRoot: URL) -> ReplyCompletionLedger {
        ReplyCompletionLedger(door: .mirrorReply, dataRoot: dataRoot) { root, session, run, _, _ in
            try await TurnRunner.savedTranscriptReply(dataRoot: root, sessionId: session, runId: run)
        }
    }

    static func retainMirrorIntent(sessionId: String, runId: String, dataRoot: URL, requiresAnchor: Bool = true) async throws {
        guard !requiresAnchor || sessionId == ConversationAnchor.currentSessionId(dataRoot: dataRoot),
              let response = try await TurnRunner.savedTranscriptReply(dataRoot: dataRoot,
                  sessionId: sessionId, runId: runId),
              !response.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let path = DataRootPaths.liveTranscript(sessionId, in: dataRoot)
        let read = try await DurableFiles.withFileLock(path) { try await StandingTranscripts.saved(at: path) }
        guard let reply = read.rows.last(where: { $0.role == "assistant" && $0.savedRunID == runId }), let rowId = reply.row.id,
            let ask = read.rows.last(where: { $0.role == "user" && $0.savedRunID == runId }), ask.facts["origin"] == nil,
            ask.facts[CognitiveMechanicalRowKind.metadataKey] == nil, case .object(let envelope)? = ask.facts["envelope"],
            envelope["agent"] == nil, case .string(let surface)? = envelope["surface"], mirrorDoors[surface] != nil else { return }
        let deliveryId = "anchor-mirror:" + rowId
        let digest = SHA256Hex.of(Data((rowId + "\u{1f}" + response.output).utf8))
        var route: AgentBridgeCompletionRoute?
        var preparationError: Error?
        do {
            guard let telegram = try await TelegramSessionStore(dataRoot: dataRoot).outboundDestination(sessionId: sessionId) else { return }
            route = AgentBridgeCompletionRoute(surface: "telegram", sessionId: sessionId,
                destinationId: String(telegram.chatId), threadId: telegram.threadId.map(String.init),
                sourceKey: surface, correlationId: reply.facts["resultDelivery"]?.objectValue?["eventId"]?.stringValue)
        } catch { preparationError = error }
        let lifecycle = mirrorLifecycle(dataRoot: dataRoot)
        if preparationError == nil, let route,
           try await lifecycle.attachRoute(route, deliveryId: deliveryId, requestDigest: digest, sessionId: sessionId) { return }
        switch try await lifecycle.claim(deliveryId: deliveryId, requestDigest: digest, sessionId: sessionId,
                                         responseRunId: runId, route: route, source: surface) {
        case .start, .inProgress:
            try await lifecycle.cacheResponse(response, deliveryId: deliveryId, requestDigest: digest)
        case .cached: break
        case .settled, .outcomeUnknown, .conflict: throw ReplyCompletionLedger.LifecycleError.requestConflict
        }
        if let preparationError {
            try await lifecycle.recordDelivery(AgentBridgeCompletionDelivery(status: "owed", surface: "telegram",
                delivery: "anchor_mirror", artifactCount: 1, attempts: 0, reason: preparationError.localizedDescription),
                deliveryId: deliveryId, requestDigest: digest)
            throw preparationError
        }
    }

    public func reconcileReplyMirror() async throws {
        let lifecycle = Self.mirrorLifecycle(dataRoot: dataRoot)
        try await lifecycle.reconcileInterruptedClaims()
        var failures: [String] = []
        for row in try await lifecycle.reconciliationRows() where (row.status == "owed" || row.status == "sent_unconfirmed") && !row.routeSettled {
            do {
                try Task.checkCancellation()
                guard let response = row.response else { continue }
                guard let route = row.route else {
                    if let session = response.sessionId {
                        try await Self.retainMirrorIntent(sessionId: session, runId: response.runId, dataRoot: dataRoot, requiresAnchor: false)
                    }
                    continue
                }
                guard let surface = route.sourceKey else { continue }
                let text = "[\(Self.mirrorDoors[surface] ?? surface)]\n" + response.output
                let turn = Turn(dataRoot: dataRoot, run: response.runId, session: response.sessionId)
                    .with(\.envelope, .native("reply_mirror:" + row.id, surface: surface))
                    .with(\.verifiedSessionID, response.sessionId)
                _ = await AgentBridgeCompletionRouter.deliver(turn: turn, deliveryId: row.id, requestDigest: row.digest,
                    text: text, attachments: response.attachments ?? [], route: route,
                    sender: makeSender(surface != "ios" || route.correlationId != nil, { config, chatID in
                        TelegramPollLoop.inboundAuthorizationDecision(allowedChatIds: config.allowedChatIds,
                            allowedUserIds: config.allowedUserIds, chatId: chatID, fromUserId: chatID > 0 ? chatID : nil) == .allowed
                    }), lifecycle: lifecycle, notifyRequestedResult: false)
            } catch is CancellationError { throw CancellationError() }
            catch { failures.append("Reply mirror \(row.id): \(error.localizedDescription)") }
        }
        guard failures.isEmpty else {
            throw NSError(domain: "NativeAgent.ReplyMirror", code: 1, userInfo: [NSLocalizedDescriptionKey: failures.joined(separator: "; ")])
        }
    }

    public func returnSettledDeskWaits() async throws {
        let store = DeskStore(dataRoot: dataRoot)
        let state = try await store.liveState()
        let plan = DeskSequencing.compute(state)
        var failures: [String] = []
        for item in state.items.sorted(by: { $0.handle < $1.handle }) {
            if item.continuation?.reason == DeskContinuation.parkedReason, plan.byHandle[item.handle]?.isReady != true { continue }
            do { try await returnIfSettled(item, store: store) }
            catch is CancellationError { throw CancellationError() }
            catch { failures.append("Desk item \(item.alias): \(error.localizedDescription)") }
        }
        guard failures.isEmpty else {
            throw NSError(domain: "NativeAgent.DeskWaits", code: 1, userInfo: [NSLocalizedDescriptionKey: failures.joined(separator: "; ")])
        }
    }

    private func returnIfSettled(_ item: DeskItem, store: DeskStore) async throws {
        guard var record = item.continuation, !item.waitsOnParty, !item.status.isTerminal else { return }
        let interrupted = record.state == .running ? record.processID != DeskContinuationScope.processID
            : record.state == .ready && record.reason == "turn_interrupted"
        guard record.state == .ready || interrupted else { return }
        let expected = record.revision
        if interrupted {
            guard try !checkpointed(record) else { return }
            record.state = .blocked
            record.reason = "turn_interrupted"
            record.revision = UUID().uuidString
            try await store.setContinuation(item.handle, expectedRevision: expected, record: record)
            return
        }
        var waiting = false
        var unknown: [String] = []
        var settled: [DeskContinuation.Step] = []
        for var step in record.pending {
            switch try helperReceipt(step) {
            case .settled(let receipt):
                step.result = receipt
                step.owner = nil
                settled.append(step)
            case .waiting: waiting = true
            case .unknown(let why): unknown.append("\(step.tool) \(step.id): \(why)")
            }
        }
        guard unknown.isEmpty else {
            record.state = .blocked
            record.reason = "domain_verification_required: " + unknown.prefix(3).joined(separator: ", ")
            record.revision = UUID().uuidString
            try await store.setContinuation(item.handle, expectedRevision: expected, record: record)
            return
        }
        guard !waiting else { return }
        record.settled += settled
        record.pending = []
        let helper = record.helperDefinition != nil
        let home = helper ? nil : try await WorkConversation.home(item.handle, asked: record.sessionID, dataRoot: dataRoot)
        var lines = record.settled.suffix(12).map { "\($0.id) \($0.tool): \($0.result ?? "")" }
        if home == nil {
            lines.insert("Remaining work: " + record.remainingWork, at: 0)
            if !record.lastReply.isEmpty { lines.append("Your last reply: " + String(record.lastReply.prefix(1_000))) }
        }
        let shown = lines.joined(separator: "\n")
        let reply: String? = try helper || home != nil ? nil : JSONValue.object(record.envelope).serialize(pretty: false)
        let whose = helper ? "A helper's Desk item" : "Your Desk item"
        let named = "\(whose) \(item.alias) (\"\(String(item.title.prefix(80)))\")"
        let words = record.reason == DeskContinuation.parkedReason ? "\(named) is ready to continue."
            : "What \(named) waited on came back; it is yours to go on with."
        var news = Happening(.returned, subject: "desk:" + item.handle, door: "desk", words: words,
            once: "desk:" + item.handle + ":" + record.runID, route: helper ? nil : home ?? record.sessionID, reply: reply, peers: record.peerSources,
            shows: shown, cause: Experience.answer(run: record.runID), taskAccess: record.fileAccessCeiling)
        news.ownWork = record.ownWork
        try await Attention.postChecked(news, dataRoot: dataRoot)
        record.state = .complete
        record.reason = "returned"
        record.revision = UUID().uuidString
        try await store.setContinuation(item.handle, expectedRevision: expected, record: record)
    }

    private func checkpointed(_ record: DeskContinuation) throws -> Bool {
        guard let session = record.sessionID else { return false }
        for turn in try TurnCheckpoint.turnIds(dataRoot: dataRoot, sessionId: session) {
            if try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: session, turnId: turn)?.runId == record.runID { return true }
        }
        return false
    }

    private enum Receipt { case settled(String), waiting, unknown(String) }

    private func helperReceipt(_ step: DeskContinuation.Step) throws -> Receipt {
        guard step.owner == "helper" else { return .unknown("its outcome has no receipt this wait can read") }
        guard let ownerID = step.ownerID, let botID = UUID(uuidString: ownerID),
              let requestID = step.requestID, let request = UUID(uuidString: requestID) else {
            return .unknown("helper run has no exact request reference")
        }
        let queue = BotRunQueue(dataRoot: dataRoot)
        guard try queue.presence(bot: botID, requestID: request) == .absent else { return .waiting }
        if let detail = try queue.refusal(bot: botID, requestID: request) {
            return .unknown("helper request \(requestID) was refused before execution: \(detail)")
        }
        let entry: ShelfEntry
        do { entry = try ShelfStore(dataRoot: dataRoot).entry(request) }
        catch StandingBotsError.notFound { return .unknown("helper request \(requestID) has no queued request, live claim, or result") }
        guard entry.botId == botID, entry.id == request else { throw DeskContinuationError.unsafe }
        guard entry.runtimeStatus == .completed else {
            return .unknown("helper request \(requestID) ended \(entry.runtimeStatus.rawValue)")
        }
        return .settled("helper request \(requestID) completed")
    }

    public func resumeTurn(_ checkpoint: TurnCheckpoint, turn parent: Turn?, userAuthorized: Bool = false) async throws {
        guard try DataRootLife.isCurrent(checkpoint.lifeID, in: dataRoot) else { throw CancellationError() }
        guard let surface = checkpoint.replyRoute["surface"]?.stringValue else { throw DeskContinuationError.unavailable }
        let route = AgentBridgeCompletionRoute(surface: surface, sessionId: checkpoint.sessionId,
            destinationId: checkpoint.replyRoute["destinationId"]?.stringValue, threadId: checkpoint.replyRoute["threadId"]?.stringValue,
            sourceKey: checkpoint.replyRoute["sourceKey"]?.stringValue, replyTo: checkpoint.replyRoute["replyTo"]?.stringValue,
            correlationId: checkpoint.replyRoute["correlationId"]?.stringValue, requesterUserId: checkpoint.replyRoute["requesterUserId"]?.stringValue)
        let resume: @Sendable () async throws -> Void = {
            try await resumeCheckpoint(checkpoint, route: route, parent: parent, userAuthorized: userAuthorized)
        }
        if route.kind == .callerResult {
            try await engine.agents.tasks.resume(route, runID: checkpoint.runId, operation: resume)
        } else { try await resume() }
    }

    private func resumeCheckpoint(_ checkpoint: TurnCheckpoint, route: AgentBridgeCompletionRoute, parent: Turn?, userAuthorized: Bool) async throws {
        guard let saved = TurnEnvelope.fromPersistedMetadata(.object(checkpoint.envelope)),
              let name = checkpoint.capabilityProfile,
              let profile = NativeAgentAppChatSurfaceProfile(rawValue: name),
              let sources = checkpoint.peerSources else {
            throw DeskContinuationError.unavailable
        }
        let unrouted = checkpoint.attentionBatchID != nil && checkpoint.replyRoute["unrouted"] == .bool(true)
        let envelope = saved.replacing(commandSignatureVerified: .some(checkpoint.commandSignatureVerified),
            deliveryRoute: unrouted ? .some(nil) : nil, declaredRemote: .some(checkpoint.declaredRemote))
        let request = followUpRequest(message: checkpoint.userMessage, sessionID: checkpoint.sessionId,
            fileAccess: checkpoint.fileAccess, surface: checkpoint.surface, envelope: envelope,
            replyRoute: unrouted ? nil : route.chatToolReplyRoute, pinnedRunID: checkpoint.runId)
        _ = try TrustCenter(dataRoot: dataRoot).loadAuthorizationSnapshotChecked()
        let client = engine.chatClient(profile: profile, approvalFiler: profile == .telegram ? telegramApprovalFiler() : nil)
        let store = DeskStore(dataRoot: dataRoot)
        let item = try await store.liveState().items.first { $0.continuation?.runID == checkpoint.runId }
        let journal: DeskContinuationTurn?
        if let item, let record = item.continuation {
            guard item.status != .canceled else {
                throw DeskContinuationError.unavailable
            }
            journal = DeskContinuationTurn(store: store, record: record, handle: item.handle)
        } else { journal = nil }
        var turn = try OwnLineDoor.dressed(request.turn(dataRoot: dataRoot, id: checkpoint.turnId, parent: parent), session: checkpoint.sessionId,
                                           dataRoot: dataRoot)
        if let ownWork = checkpoint.ownWork { turn.ownWork = ownWork }
        let current = parent.map { PeerDataTaint.carried(turn: $0) }
        turn.peerSteering = PeerDataTaint(dataRoot: turn.dataRoot, restoring: sources + (current?.sources ?? []),
            elevated: current?.elevated ?? [])
        if let ceiling = checkpoint.fileAccessCeiling { turn.fileAccessCeiling = ceiling }
        guard let response = try await runOwnedContinuation(request, checkpoint: checkpoint,
            turn: turn, journal: journal, userAuthorized: userAuthorized, operation: { turn in
                try await client.resumeTurn(currentCheckpoint(checkpoint), request: request, turn: turn, work: .init(journal: journal))
            }) else { return }
        if checkpoint.hasRedeliveryOwner {
            let digest = CodexCompletionTranscriptEvidence.responseDigest(sessionId: checkpoint.sessionId,
                runId: checkpoint.runId, content: response.output, attachments: response.attachments ?? [])
            let delivery = try await settleReply(response: response, route: route, envelope: envelope, turn: turn,
                settlement: .durable(deliveryID: "turn-restart.\(checkpoint.runId)", requestDigest: digest))
            guard ["completed", "sent_unconfirmed", "failed_before_answer"].contains(delivery) else { return }
            if checkpoint.owedDelivery(status: "completed") != nil {
                try await TurnRunner.settleReplyCheckpoint(dataRoot: dataRoot,
                    sessionId: checkpoint.sessionId, runId: checkpoint.runId, verdict: delivery)
            } else {
                try checkpoint.remove(dataRoot: dataRoot)
            }
            if delivery != "completed" {
                try await journal?.block(reason: "reply_delivery_\(delivery)")
                return
            }
        } else if checkpoint.helperDefinition == nil, let kind = route.kind, kind == .local || kind == .callerResult {
            await MainActor.run {
                ChatTurnCompleted.post(sessionID: checkpoint.sessionId)
            }
            if kind == .callerResult {
                StoreChangeBus.shared.emit(StoreChange(store: .replyDelivery,
                    path: DataRootPaths.liveTranscript(checkpoint.sessionId, in: dataRoot)))
            }
        }
        if response.terminalState == .completed {
            if let journal, await journal.snapshot().pending.isEmpty { try await journal.delivered() }
        }
    }

    private func currentCheckpoint(_ checkpoint: TurnCheckpoint) throws -> TurnCheckpoint {
        guard let current = try TurnCheckpoint.read(dataRoot: dataRoot,
            sessionId: checkpoint.sessionId, turnId: checkpoint.turnId), current.updatedAt == checkpoint.updatedAt else {
            throw DeskContinuationError.conflict
        }
        return current
    }

    private func runOwnedContinuation(_ request: TurnRequest, checkpoint: TurnCheckpoint,
        turn: Turn, journal: DeskContinuationTurn?, userAuthorized: Bool,
        operation: @escaping @Sendable (Turn) async throws -> ChatResponse?) async throws -> ChatResponse? {
        guard request.surface == "bot" else {
            return try await TurnAdmission.shared.runAlone(dataRoot: dataRoot, sessionID: turn.session, runID: turn.run, turn: turn,
                operation: operation)
        }
        guard let saved = checkpoint.helperDefinition else {
            throw DeskContinuationError.unavailable
        }
        let bot = try JSONDecoder().decode(BotDefinition.self, from: saved.serializedData(pretty: false))
        guard bot.sessionID == request.sessionID else {
            throw DeskContinuationError.unavailable
        }
        let evidence = try await TurnTracePersistLane(dataRootOverride: dataRoot)
            .terminalEvidence(forTurn: checkpoint.turnId, acceptedAt: checkpoint.acceptedAt)
        guard !evidence.hasTerminal else {
            throw DeskContinuationError.conflict
        }
        let admission = try currentCheckpoint(checkpoint).admittedRoute(for: turn)
        let runner = engine.bots.makeRunner(session: engine.standingBotSession(continuation: journal))
        let entry = try await runner.resume(bot: bot, message: request.message, parent: turn, scope: .init(), savedAdmission: admission) { _ in
            await UnattendedWork.checkedRefusal(dataRoot: dataRoot, userAuthorizedRecovery: userAuthorized) != nil
        }
        let response = StandingBotContinuity.response(BotTurnReply(reply: entry.actualReply, artifacts: entry.artifacts ?? [],
            status: entry.runtimeStatus, detail: entry.statusDetail, model: entry.model, approvalID: entry.approvalID),
            sessionID: bot.sessionID, runID: entry.id.uuidString)
        if entry.runtimeStatus == .completed, let journal {
            try await journal.completeResponse(JSONValue.fromEncodable(response), reply: response.output,
                peerSources: turn.peerSteering?.checkpointSources ?? [])
        }
        return response
    }

    public func continueChatToolApproval(sessionID: String, turn: Turn, prompt: String,
                                         fileAccess: String) async throws {
        guard let envelope = turn.envelope else {
            throw ToolFailureError("The approval continuation has no recorded origin. Nothing ran.",
                effects: .none, code: "approval_origin_unavailable")
        }
        try await runApprovalAdmission(envelope: envelope, prompt: prompt, turn: turn) { turn in
            do {
                let response = try await runApprovalFollowUp(sessionID: sessionID, envelope: envelope, prompt: prompt,
                    fileAccess: fileAccess, turn: turn)
                if let route = redeliveryRoute(envelope, sessionID: sessionID) {
                    _ = try await settleReply(response: response, route: route, envelope: envelope, turn: turn, settlement: .approvalClaim)
                }
                guard response.terminalState == .completed, !response.isSilentCompletion else {
                    throw CardFollowUpUnfinished(errorDescription: "The approval report did not finish with an answer.",
                                                  stopped: response.terminalState == .stopped)
                }
            } catch let unfinished as CardFollowUpUnfinished { throw unfinished }
            catch {
                throw CardFollowUpUnfinished(errorDescription: error.localizedDescription)
            }
        }
    }

    public func continueInteractionCard(sessionID: String, turn: Turn, prompt: String) async throws {
        guard let envelope = turn.envelope else {
            throw ToolFailureError("The card's continuation has no recorded origin. Nothing ran.", effects: .none, code: "card_origin_unavailable")
        }
        let fileAccess = turn.fileAccess ?? "auto"
        try await runApprovalAdmission(envelope: envelope, prompt: prompt, turn: turn) { turn in
            let response: ChatResponse
            do {
                response = try await runApprovalFollowUp(sessionID: sessionID, envelope: envelope, prompt: prompt, fileAccess: fileAccess, turn: turn)
            } catch is CancellationError { throw CancellationError() }
            catch {
                throw CardFollowUpUnfinished(errorDescription: "The follow-up started but did not finish, and is not run twice: "
                    + error.localizedDescription)
            }
            do {
                if AgentBridgeCompletionRoute.Kind(surface: envelope.replyRoute.surface) == .callerResult {
                    guard response.terminalState == .completed, !response.isSilentCompletion else { return }
                    let contacts = try AgentPeerStore(dataRoot: dataRoot).list()
                        .filter { sessionID.hasPrefix(ChatSessionRetention.contactSessionPrefix(owner: $0.id)) }
                    guard contacts.count == 1, let contact = contacts.first else {
                        throw ToolFailureError("No one saved contact owns this conversation.", effects: .none, code: "card_contact_unavailable")
                    }
                    let root = dataRoot
                    let client = engine.chatClient(profile: .bridge)
                    try await settle {
                        try await AgentContactHeldAnswer.hold(dataRoot: root, peer: contact, session: sessionID,
                            deliveryID: "card:" + response.runId, response: response, client: client, turn: turn)
                    }
                } else if let route = redeliveryRoute(envelope, sessionID: sessionID) {
                    let digest = CodexCompletionTranscriptEvidence.responseDigest(sessionId: sessionID, runId: response.runId,
                        content: response.output, attachments: response.attachments ?? [])
                    _ = try await settleReply(response: response, route: route, envelope: envelope, turn: turn,
                        settlement: .durable(deliveryID: "card:" + response.runId, requestDigest: digest))
                }
            } catch {
                throw CardFollowUpUnfinished(errorDescription: "The answer is saved in this conversation but did not reach whoever asked: "
                    + error.localizedDescription)
            }
        }
    }

    private func redeliveryRoute(_ envelope: TurnEnvelope, sessionID: String) -> AgentBridgeCompletionRoute? {
        let saved = envelope.replyRoute
        let route = AgentBridgeCompletionRoute(surface: saved.surface, sessionId: sessionID,
            destinationId: saved.destinationId, threadId: saved.threadId, sourceKey: saved.sourceKey,
            replyTo: saved.replyTo, correlationId: saved.correlationId, requesterUserId: saved.requesterUserId)
        return route.kind?.hasRedeliveryOwner == true ? route : nil
    }

    private func runApprovalFollowUp(sessionID: String, envelope: TurnEnvelope, prompt: String,
                                     fileAccess: String, turn: Turn) async throws -> ChatResponse {
        let door = ConversationSurfaceProfile(envelope.surface)
        let response: ChatResponse
        if door.id == "bot" {
            guard let bot = try BotDefinitionStore(dataRoot: dataRoot).definition(forSession: sessionID),
                  bot.deleted != true else {
                throw BotRunnerError.cannotRun("The approval's helper definition is unavailable. Repair its exact helper ownership before continuing.")
            }
            let runner = engine.bots.makeRunner(session: engine.standingBotSession(fileAccess: fileAccess))
            let followUp = followUpRequest(message: prompt, sessionID: sessionID, fileAccess: fileAccess,
                surface: envelope.surface, envelope: envelope, replyRoute: envelope.replyRoute, attribution: turn.messageAttribution).turn(dataRoot: dataRoot, parent: turn)
            let entry = try await runner.ask(bot: bot.id, question: prompt, parent: followUp, scope: .init())
            response = StandingBotContinuity.response(BotTurnReply(reply: entry.actualReply,
                artifacts: entry.artifacts ?? [], status: entry.runtimeStatus, detail: entry.statusDetail,
                model: entry.model, approvalID: entry.approvalID), sessionID: sessionID, runID: entry.id.uuidString)
        } else {
            let profile: NativeAgentAppChatSurfaceProfile
            if door.isAgentBridge || AgentBridgeCompletionRoute.Kind(surface: envelope.replyRoute.surface) == .callerResult { profile = .bridge }
            else if door.isIOSRemote { profile = .ios }
            else if door.id == "chat" { profile = .mac }
            else if let supported = NativeAgentAppChatSurfaceProfile(rawValue: door.id) { profile = supported }
            else {
                throw NSError(domain: "ApprovalContinuation", code: 400, userInfo: [
                    NSLocalizedDescriptionKey: "Unsupported approval continuation surface: \(door.id). Repair the card's origin before continuing."
                ])
            }
            let client = engine.chatClient(profile: profile,
                approvalFiler: profile == .telegram ? telegramApprovalFiler() : nil)
            let request = followUpRequest(message: prompt, sessionID: sessionID, fileAccess: fileAccess,
                surface: envelope.surface, envelope: envelope, replyRoute: envelope.replyRoute, attribution: turn.messageAttribution)
            let held = request.turn(dataRoot: turn.dataRoot, id: turn.id, parent: turn)
            response = try await request.chat(on: client, holding: held)
        }
        return response
    }

    private func followUpRequest(message: String, sessionID: String?, fileAccess: String, surface: String,
        envelope: TurnEnvelope, replyRoute: TurnEnvelope.DeliveryRoute?, attribution: MessageAttribution? = nil, pinnedRunID: String?? = nil) -> TurnRequest {
        TurnRequest(message: message, sessionID: sessionID, fileAccess: fileAccess,
            surface: surface, suppressUserAppend: true, envelope: envelope, verifiedSessionID: .some(sessionID),
            verifiedChatID: .some(envelope.verifiedChatId), verifiedUserID: .some(envelope.verifiedUserId),
            replyRoute: replyRoute, attribution: attribution, pinnedRunID: pinnedRunID)
    }

    private func runAdmittedContinuation(turn: Turn, prompt: String, surface: String,
        operation: @escaping @Sendable (Turn) async throws -> Void) async throws {
        let result = try await TurnAdmission.shared.run(dataRoot: dataRoot, sessionID: turn.session,
            arrival: TurnArrival(words: prompt, surface: surface, row: .hidden, cardAnswer: true),
            runID: turn.run, turn: turn, operation: operation)
        guard case .steered(let reader) = result else { return }
        do {
            try await ChatTurnSteering.shared.waitForEnd(reader)
            let evidence = try await TurnTracePersistLane(dataRootOverride: dataRoot)
                .terminalEvidence(forTurn: reader.turnID, acceptedAt: nil)
            guard evidence.state == .completed, try await MessageDelivery.savedAnswer(reader, root: dataRoot).completedWords else {
                throw CardFollowUpUnfinished(errorDescription: "The turn that took the card report has no confirmed answer (\(evidence.state?.rawValue ?? "unknown")).",
                                              stopped: evidence.state == .stopped)
            }
        } catch let unfinished as CardFollowUpUnfinished { throw unfinished }
        catch {
            throw CardFollowUpUnfinished(errorDescription: "I couldn’t confirm the answer to the card report. " + error.localizedDescription)
        }
    }

    private func runApprovalAdmission(envelope: TurnEnvelope, prompt: String, turn: Turn,
        operation: @escaping @Sendable (Turn) async throws -> Void) async throws {
        let turn = turn.with(\.messageAttribution, MessageAttribution(.body, relay: .init(surface: "approval")))
        if ConversationSurfaceProfile(envelope.surface).id == "bot" {
            try await operation(turn)
            return
        }
        guard envelope.surface.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "telegram" else {
            try await TurnAdmission.withStopRegistration(turn: turn, sessionID: turn.session) { held in
                try await runAdmittedContinuation(turn: held, prompt: prompt, surface: envelope.surface, operation: operation)
            }
            return
        }
        let threadID = envelope.replyRoute.threadId.flatMap(Int.init)
        guard let rawChatID = envelope.verifiedChatId, let chatID = Int(rawChatID),
              envelope.replyRoute.destinationId == rawChatID,
              envelope.replyRoute.threadId == nil || threadID != nil else {
            throw NSError(domain: "ApprovalContinuationAdmission", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The saved Telegram destination is unavailable."])
        }
        try await TelegramTurns.shared.runApprovalContinuation(
            destination: TelegramDestination(chatId: chatID, threadId: threadID),
            text: prompt, turn: turn, operation: { held in
                try await runAdmittedContinuation(turn: held, prompt: prompt, surface: envelope.surface, operation: operation)
            })
    }

    private enum ReplySettlement {
        case durable(deliveryID: String, requestDigest: String)
        case approvalClaim
    }

    private func settleReply(response: ChatResponse, route: AgentBridgeCompletionRoute, envelope: TurnEnvelope, turn: Turn,
                             settlement: ReplySettlement) async throws -> String {
        let requiresDestinationMatch: Bool
        switch settlement {
        case .durable: requiresDestinationMatch = true
        case .approvalClaim: requiresDestinationMatch = false
        }
        let sender = makeSender(false) { config, chatID in
            (!requiresDestinationMatch || route.destinationId == envelope.verifiedChatId)
                && TelegramPollLoop.inboundAuthorizationDecision(
                    allowedChatIds: config.allowedChatIds, allowedUserIds: config.allowedUserIds,
                    chatId: chatID, fromUserId: envelope.verifiedUserId.flatMap(Int.init)
                ) == .allowed
        }
        switch settlement {
        case .durable(let deliveryID, let digest):
            let lifecycle = ReplyCompletionLedger.humanReplies(dataRoot: dataRoot, ownerInstanceId: ReplyCompletionLedger.processOwnerInstanceId)
            _ = try TrustCenter(dataRoot: dataRoot).loadAuthorizationSnapshotChecked()
            if response.terminalState == .stopped || response.terminalState == .failed {
                return try await sender.deliverReply(response, deliveryId: deliveryID, route: route,
                    priorVerdict: nil, notifyRequestedResult: false).status
            }
            guard let release = lifecycle.carry(deliveryID) else { return "owed" }
            defer { release() }
            let cached: String? = try await settle {
                switch try await lifecycle.claim(deliveryId: deliveryID, requestDigest: digest,
                    sessionId: response.sessionId, responseRunId: response.runId, route: route) {
                case .start, .inProgress:
                    try await lifecycle.cacheResponse(response, deliveryId: deliveryID, requestDigest: digest)
                case .cached: break
                case .settled(let delivery):
                    return delivery?.status ?? "unknown"
                case .outcomeUnknown, .conflict:
                    throw ReplyCompletionLedger.LifecycleError.requestConflict
                }
                return nil
            }
            if let cached { return cached }
            let delivery = await AgentBridgeCompletionRouter.deliver(
                turn: turn, deliveryId: deliveryID, requestDigest: digest, text: response.output,
                attachments: response.attachments ?? [], route: route, sender: sender, lifecycle: lifecycle,
                notifyRequestedResult: false)
            return delivery.status
        case .approvalClaim:
            let delivery = try await sender.deliverReply(response, deliveryId: response.runId, route: route,
                priorVerdict: nil, notifyRequestedResult: false)
            return delivery.status
        }
    }
}
