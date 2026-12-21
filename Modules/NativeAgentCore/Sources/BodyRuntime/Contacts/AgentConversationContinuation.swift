import MacNerves
import SenseCore
import MindCore
import ProviderRouting
import CryptoKit
import DeskCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `AgentConversationContinuation.swift` | Queued send resumption, delayed contact replies and retained reply delivery. |

public struct AgentConversationContinuation: Sendable {
    let dataRoot: URL
    let engine: NativeAgentEngine.Reference
    let grok: GrokInboundReply
    private let dotTransport: ChatGPTDotIPCTransport
    private let dot: ChatGPTDotConversation
    let completionSender: any AgentBridgeCompletionSending
    private let pushOwner = UUID()
    private struct ReplyWork: Sendable {
        var tasks: [String: Task<Void, Never>] = [:]
        var pending: Set<String> = []
        var stopped = false
        var queuesResumed = false
        var healthGeneration: UInt64 = 0
        var lastHealthDigest: [AgentConversationRecord.PeerHealthInput]?
        var inFlightHealthDigest: [AgentConversationRecord.PeerHealthInput]?
    }
    private final class Work: Sendable {
        let state = Mutex(ReplyWork())
    }
    private let replyWork = Work()

    init(dataRoot: URL, engine: NativeAgentEngine.Reference, grok: GrokInboundReply, dot: ChatGPTDotConversation, dotTransport: ChatGPTDotIPCTransport,
         completionSender: any AgentBridgeCompletionSending) {
        self.dataRoot = dataRoot
        self.engine = engine
        self.grok = grok
        self.dot = dot
        self.dotTransport = dotTransport
        self.completionSender = completionSender
    }

    var store: AgentConversationStore { AgentConversationStore(dataRoot: dataRoot) }
    var lifecycle: ReplyCompletionLedger {
        ReplyCompletionLedger.contactReplies(dataRoot: dataRoot)
    }

    private func resumeQueues(workspace: WorkspaceOperation) async throws {
        try Task.checkCancellation()
        let restoreQueues = replyWork.state.withLock { state in
            if state.stopped { state.queuesResumed = false }
            state.stopped = false
            return !state.queuesResumed
        }
        let store = store
        if restoreQueues {
            await OneClock.at(dataRoot).handle("agent") { _, _ in
                _ = try store.records(reconcilingApprovals: false)
                StoreChangeBus.shared.emit(.init(store: .replyDelivery, path: store.fileURL))
            }
        }
        await AgentDiscoverySession.shared.watchInstalls(dataRoot: dataRoot)
        try Task.checkCancellation()
        dotTransport.listen()
        try await dot.resumeAdmissions()
        try Task.checkCancellation()
        await AgentA2APushReceiver.shared.installInvalidator(owner: pushOwner) { peer, task in
            do {
                for row in try store.records() where row.agent == "peer:" + peer
                    && row.automaticRead && row.phase == "waiting"
                    && (row.readInput?["task_id"] == .string(task) || row.receiptField("task_id") == .string(task)) {
                    _ = try store.update(id: row.id, operationID: row.operationID, touch: false) { if $0.phase == "waiting" { $0.nextReadAt = Date() } }
                }
            } catch {
                RepairOwed.owe(dataRoot, id: "contact-push:" + peer, kind: .message,
                    operation: "contact.push.invalidate:" + peer, owner: task,
                    words: "The contact's task changed, but its waiting conversation could not be marked for reading: "
                        + error.localizedDescription,
                    lever: "Repair the conversation store, then read this retained task; do not resend its message.")
            }
        }
        try Task.checkCancellation()
        if restoreQueues { AgentRecipeStore.load(dataRoot: dataRoot) }
        try await grok.resumeHandOvers(dataRoot: dataRoot, continuation: self)
        try Task.checkCancellation()
        guard restoreQueues else { return }
        let peers = try AgentPeerStore(dataRoot: dataRoot).listIfPresent()
        let dotAgents = peers.map { Set($0.filter { $0.ability == nil && ChatGPTDotIPCTransport.owns($0) }.map { "peer:" + $0.id }) }
        if let peers, let dotAgents {
            _ = try store.dropUnsettleable(dot: dotAgents, saved: Set(peers.map { "peer:" + $0.id }))
        }
        let recovery = try await AgentConversationSession.orphanedQueues(dataRoot: dataRoot, peers: peers) { row, peer in
            try await self.readReply(input: ["agent": .string(row.agent), "conversation_id": .string(row.conversationID!),
                "details": .bool(true)], row: row, peer: peer)
        }
        var waitingForContacts = recovery.waitingForContacts
        for row in recovery.rows {
            if dotAgents?.contains(row.agent) == true { continue }
            let session = row.scopeSessionID, surface = row.sourceSurface
            let tools = try engine.resolve().toolDispatchClient(enforceAppAutonomy: false)
            var turn = Turn(dataRoot: dataRoot, session: session)
            turn.verifiedSessionID = session
            turn.envelope = .current(turn: nil, surface: surface)
            let resumed = AgentConversationSession.resumeQueued(turn: turn, mac: .init(dataRoot: dataRoot), conversation: .init(),
                workspace: workspace, row, dataRoot: dataRoot) { tool, input, turn, conversation, mac in
                let chain = try makeGatedToolDispatchClient(tools: tools, jobStore: engine.resolve().agentJobs.store, fileAccess: "auto", dataRoot: dataRoot,
                    verifiedSessionId: session)
                var invocation = ChatToolInvocation().serving(conversation: conversation.internalRead)
                invocation.macOperation = mac
                return try await chain.dispatch(tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
            }
            if !resumed { waitingForContacts = true }
        }
        if !waitingForContacts { replyWork.state.withLock { $0.queuesResumed = true } }
    }

    public func stop() async {
        await settle {
            let tasks = replyWork.state.withLock { state in
                state.stopped = true
                state.healthGeneration &+= 1
                state.lastHealthDigest = nil
                state.inFlightHealthDigest = nil
                return Array(state.tasks.values)
            }
            for task in tasks { task.cancel() }
            for task in tasks { await task.value }
            await OneClock.at(dataRoot).release("agent")
            await grok.stop()
            await AgentA2APushReceiver.shared.removeInvalidator(owner: pushOwner)
            await dot.stopSubscriptions()
            await dotTransport.stop()
            await AgentDiscoverySession.shared.stop()
            await AgentConversationLiveHub.shared.shutdown()
        }
    }

    public func reconcileReplies() async throws {
        let lifecycle = ReplyCompletionLedger.claudeReplies(dataRoot: dataRoot)
        let human = ReplyCompletionLedger.humanReplies(dataRoot: dataRoot)
        var firstError: Error?
        for owner in [lifecycle, human, self.lifecycle] {
            do {
                _ = try await owner.reconcileInterruptedClaims()
                try await owner.reconcileSavedDeliveries(sender: completionSender,
                    client: engine.resolve().chatClient(profile: .bridge), notifyRequestedResult: owner.receiptURL != human.receiptURL)
            } catch is CancellationError { throw CancellationError() }
            catch {
                if firstError == nil { firstError = error }
                nativeLog("Reply recovery for %@ failed: %@", owner.receiptURL.path, error.localizedDescription)
            }
        }
        let owed = Set(try await self.lifecycle.reconciliationRows().filter { $0.status == "owed" || $0.status == "sent_unconfirmed" }.map(\.id))
        for row in try store.records() where row.phase == "attention" && row.receipt != nil
            && owed.contains("agent-conversation:" + row.operationID)
            && !(row.deliveryState == "delivering" && row.automaticRead) && row.shownInline != row.operationID + ":ready" {
            _ = try store.update(id: row.id, operationID: row.operationID, touch: false) {
                $0.deliveryState = "delivering"; $0.automaticRead = true; $0.nextReadAt = Date()
            }
        }
        if let firstError { throw firstError }
    }

    package func tick(workspace: WorkspaceOperation) async throws {
        var firstError: Error?
        do { try await resumeQueues(workspace: workspace) }
        catch is CancellationError { throw CancellationError() }
        catch { firstError = error }
        let recipes = AgentRecipeStore.snapshot()
        let dotAgents = Set(try AgentPeerStore(dataRoot: dataRoot).list().filter { $0.ability == nil && ChatGPTDotIPCTransport.owns(
            $0, recipes: recipes) }.map { "peer:" + $0.id })
        let rows = try store.records()
        let healthDigest = AgentConversationRecord.peerHealthDigest(rows)
        let healthFilePresent = FileManager.default.fileExists(atPath: AgentLocalHealth.url(dataRoot).path)
        let healthRefreshGeneration: UInt64? = replyWork.state.withLock { state in
            guard !state.stopped, !Task.isCancelled else { return nil }
            let needsRefresh = state.lastHealthDigest != healthDigest || !healthFilePresent
            guard needsRefresh, state.inFlightHealthDigest != healthDigest else { return nil }
            state.healthGeneration &+= 1
            state.inFlightHealthDigest = healthDigest
            return state.healthGeneration
        }
        if let generation = healthRefreshGeneration {
            let replyWork = self.replyWork
            let root = dataRoot
            Task.detached(priority: .utility) {
                let committed = await AgentContactHealth.shared.refresh(dataRoot: root)
                replyWork.state.withLock { state in
                    guard state.healthGeneration == generation else { return }
                    state.inFlightHealthDigest = nil
                    guard !state.stopped, committed else { return }
                    state.lastHealthDigest = healthDigest
                }
            }
        }
        let now = Date()
        let due = rows.filter {
            ($0.notice != nil || !dotAgents.contains($0.agent) && $0.automaticRead && ($0.phase == "waiting" || $0.deliveryState == "delivering"))
                && Self.hasPendingRead($0, at: now)
        }
        if let next = rows.filter({ $0.agent.hasPrefix("peer:") && $0.phase == "waiting" && $0.automaticRead })
            .compactMap(\.nextReadAt).filter({ $0 > now }).min() {
            do { try await OneClock.at(dataRoot).declare(.init(id: "agent:next", next: next)) }
            catch {
                RepairOwed.owe(dataRoot, id: "contact-reply-clock", kind: .message,
                    operation: "contact.reply.schedule", owner: "clock/times.json",
                    words: "The next read of a waiting reply could not be scheduled: " + error.localizedDescription,
                    lever: "Repair the clock; the next conversation change schedules it again.")
            }
        }
        for contact in Set(due.map(\.agent)) {
            replyWork.state.withLock { state in
                guard !state.stopped, !Task.isCancelled else { return }
                if state.tasks[contact] != nil { state.pending.insert(contact); return }
                state.tasks[contact] = Task {
                    let read: Bool
                    do {
                        let result = try await readDueReplies(contact: contact, noticesOnly: dotAgents.contains(contact))
                        read = result.rearm
                        if result.checked {
                            RepairOwed.settle(dataRoot, operation: "contact.reply.read:" + contact, evidence: .init(source: "contact-read", id: contact))
                        }
                    }
                    catch is CancellationError { read = false }
                    catch let failure as AgentConversationStore.Failure where failure.isMovedOn { read = false }
                    catch {
                        read = false
                        let who = (try? AgentContactIdentity(dataRoot: dataRoot)).flatMap { AgentScreen.peerName(identity: $0)(contact) } ?? contact
                        let why = error.localizedDescription
                        RepairOwed.owe(dataRoot, id: "contact-reply:" + contact, kind: .message,
                            operation: "contact.reply.read:" + contact, owner: contact,
                            words: "Reply handling for \(who) failed: " + why + (why.hasSuffix(".") ? "" : ".") + " Its saved reply remains owed.",
                            lever: "Repair the named conversation or delivery evidence, then read that contact again.")
                    }
                    await settle {
                        let rearm = replyWork.state.withLock { state in
                            state.tasks.removeValue(forKey: contact)
                            let pending = state.pending.remove(contact) != nil
                            return !state.stopped && (read || pending)
                        }
                        if rearm { StoreChangeBus.shared.emit(.init(store: .replyDelivery, path: store.fileURL)) }
                    }
                }
            }
        }
        if let firstError { throw firstError }
    }

    private func readDueReplies(contact: String, noticesOnly: Bool) async throws -> (rearm: Bool, checked: Bool) {
        var read = Set<String>()
        var rearm = false
        var checked = true
        while true {
            try Task.checkCancellation()
            let now = Date()
            guard let row = try store.records().filter({
                $0.agent == contact && !read.contains($0.operationID)
                    && ($0.notice != nil || !noticesOnly && $0.automaticRead && ($0.phase == "waiting" || $0.deliveryState == "delivering"))
                    && Self.hasPendingRead($0, at: now)
            }).sorted(by: { ($0.nextReadAt ?? .distantPast) < ($1.nextReadAt ?? .distantPast) }).first else { return (rearm, checked) }
            read.insert(row.operationID)
            if let notice = row.notice {
                rearm = true
                do {
                    try await deliver(row, receipt: .object(["event": .string(notice.event), "text": .string(notice.text)]),
                                      notice: notice)
                } catch is CancellationError { throw CancellationError() }
                catch {
                    try await repairNotice(row, notice, cause: error.localizedDescription)
                }
                continue
            }
            guard let started = row.operationStartedAt else {
                try attention(row, """
                    The accepted operation's start time is unavailable. Repair its saved operation evidence before continuing; no message was \
                    repeated.
                    """)
                continue
            }
            do {
                if row.agent.hasPrefix("bot-run:") {
                    if try await handleBotRun(row) { rearm = true }
                    continue
                }
                let peers = try AgentPeerStore(dataRoot: dataRoot).listIfPresent()
                if peers == nil, row.agent.hasPrefix("peer:") { checked = false; continue }
                rearm = true
                guard let peer = peers?.first(where: {
                    "peer:" + $0.id == row.agent
                }), [.nativeAgent, .a2a].contains(peer.transport)
                    || row.deliveryState == "delivering",
                    AgentConversationStore.sameRoute(row.peerRouteFingerprint, peer),
                    NativeAgentChatSessionID.normalizedPathComponent(row.scopeSessionID) != nil
                else {
                    try attention(row, "This contact or its conversation route changed. Reopen the conversation before continuing.")
                    continue
                }
                _ = try store.update(id: row.id, operationID: row.operationID, touch: false) {
                    $0.nextReadAt = nil
                }
                if row.deliveryState == "delivering", let receipt = row.receipt {
                    try await deliver(row, receipt: receipt, peer: peer)
                    continue
                }
                guard [.nativeAgent, .a2a].contains(peer.transport), var input = row.readInput, input["agent"] == .string(row.agent) else {
                    try attention(row, "The saved reply reference is incomplete; the message has not been sent again.")
                    continue
                }
                input["details"] = .bool(true)
                if peer.transport == .nativeAgent { input["max_chars"] = .int(16000) }
                let read = try await readReply(input: input, row: row, peer: peer)
                let receipt = try await store.retainReply(read, for: row)
                try Task.checkCancellation()
                guard case .object(let fields) = receipt else {
                    try attention(row, "The contact returned an unreadable reply record.")
                    continue
                }
                if AgentConversationSession.readRefused(receipt) || fields["needs_authentication"] == .bool(true) {
                    try attention(row, "The contact needs attention before its reply can be retrieved.", receipt: receipt)
                    continue
                }
                let settled = fields["terminal"] == .bool(true) || fields["needs_input"] == .bool(true)
                let cached = AgentConversationStore.cacheReceipt(receipt)
                var offset: TimeInterval = 60
                while started + offset <= Date() { offset += min(offset, 1800) }
                let next = started + offset
                _ = try store.update(id: row.id, operationID: row.operationID, touch: settled) {
                    $0.receipt = cached
                    if !settled, $0.phase == "waiting", $0.nextReadAt == nil { $0.nextReadAt = next }
                    if $0.conversationID == nil, let conversation = fields["conversation_id"]?.nonblankString {
                        $0.conversationID = conversation
                    }
                    if fields["needs_input"] == .bool(true), let task = fields["task_id"] {
                        $0.readInput?["task_id"] = task
                    }
                }
                if settled, row.personInitiated == true {
                    try await finish(row, delivered: true, runID: nil, sessionID: row.scopeSessionID)
                    continue
                }
                if settled {
                    try await deliver(row, receipt: cached, peer: peer)
                    continue
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                try attention(row, "The retained reply could not be read or delivered: " + error.localizedDescription
                    + ". Repair this conversation's evidence before reading it again; its original message was not repeated.")
            }
        }
    }

    private static func hasPendingRead(_ row: AgentConversationRecord, at now: Date) -> Bool {
        if row.notice != nil { return true }
        if row.notice == nil, row.agent.hasPrefix("bot-run:"), row.deliveryState != "delivering" { return true }
        return row.nextReadAt.map { $0 <= now } == true
    }

    func deliver(_ row: AgentConversationRecord, receipt: JSONValue, peer: AgentPeerContact? = nil,
                         bot: (id: UUID, name: String)? = nil, notice: AgentConversationNotice? = nil) async throws {
        if notice == nil, try store.offerReplyToInlineWait(row, receipt: receipt) {
            try await settleShownInline(row)
            return
        }
        if let bot {
            try await deliverBotResult(row, receipt: receipt, bot: bot)
            return
        }
        let contacts = try peer.map { _ in try AgentPeerStore(dataRoot: dataRoot).list() } ?? []
        let peer = try peer.map { expected in
            guard let current = contacts.first(where: { $0.id == expected.id }) else {
                throw StandingBotsError.invalidValue("The contact is no longer connected.")
            }
            return current
        }
        let deliveryID = "agent-conversation:" + row.operationID + (notice.map { ":" + $0.event } ?? "")
        let session = peer.map { ContactThread.session(owner: $0.id, conversation: row.conversationID) } ?? row.scopeSessionID
        let route = AgentBridgeCompletionRoute(asking: row, turnSessionId: session)
        let retainedReply: ContactThread.Line?
        if notice == nil, peer != nil {
            let path = dataRoot.appendingPathComponent("chat/messages/\(session).jsonl")
            let rows = try await DurableFiles.withFileLock(path) { try await DurableFiles.readJSONL(path) }
            retainedReply = rows.reversed().lazy.compactMap { value -> ContactThread.Line? in
                guard case .object(let fields) = value else { return nil }
                return ContactThread.Line(fields)
            }.first { $0.answers == row.operationID && $0.run != nil }
        } else { retainedReply = nil }
        let turnSurface: String
        let turnEnvelope: TurnEnvelope
        var origin: ChatMessageOrigin
        let incoming: String
        let attribution: MessageAttribution
        if let notice {
            turnSurface = "chat"
            turnEnvelope = TurnEnvelope.native("contact.notice").withDeliveryRoute(route.chatToolReplyRoute)
            origin = ChatMessageOrigin(surface: turnSurface, agent: "self", authored: .agent, replyTo: deliveryID)
            incoming = notice.text
            attribution = MessageAttribution(.body, relay: .init(surface: "contact.notice", replyTo: deliveryID))
        } else if let peer {
            turnSurface = "chat"
            turnEnvelope = TurnEnvelope.native("contact.reply").withDeliveryRoute(route.chatToolReplyRoute)
            origin = ChatMessageOrigin(surface: turnSurface, agent: "self", authored: .agent, replyTo: deliveryID)
            incoming = incomingText(receipt, peer: peer, label: row.label, retainedText: retainedReply?.text)
            if let fields = receipt.objectValue, AgentConversationExchange.answer(fields).text != nil
                || (retainedReply != nil && fields["reply_location"]?.objectValue != nil) {
                attribution = retainedReply.flatMap { MessageAttribution.recorded(in: $0.metadata) }
                    ?? .reply(from: fields["reply_from"]?.stringValue, through: peer.id, conversationID: row.conversationID,
                              to: deliveryID, identity: AgentContactIdentity(contacts: contacts))
            } else {
                attribution = MessageAttribution(.body, relay: .init(surface: "contact.reply", replyTo: deliveryID))
            }
        } else { throw StandingBotsError.invalidValue("A reply must have an identified author.") }
        if let peer { origin.peerSources = ["peer:" + peer.id] }
        let steeredOrigin = origin
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let digest = try await lifecycle.cachedRequestDigest(deliveryId: deliveryID)
            ?? SHA256.hash(data: try encoder.encode(receipt)).map { String(format: "%02x", $0) }.joined()
        let answered: Answered
        do {
            answered = try await answer(deliveryID, digest: digest, session: session, route: route, principal: row.agent,
                                        runID: retainedReply?.run, start: {
                _ = try store.update(id: row.id, operationID: row.operationID, touch: notice == nil) {
                    if notice == nil {
                        $0.receipt = receipt
                        $0.phase = $0.peerRefused ? "attention" : "ready"
                        $0.deliveryState = "delivering"
                        $0.shownInline = $0.operationID + ":" + $0.phase
                    }
                }
            }) { runID, binding in
                let client = try engine.resolve().chatClient(profile: .bridge)
                let request = TurnRequest(message: incoming, sessionID: session, surface: turnSurface,
                    suppressUserAppend: retainedReply != nil,
                    envelope: turnEnvelope, verifiedSessionID: session, replyRoute: route.chatToolReplyRoute,
                    origin: steeredOrigin, attribution: attribution, pinnedRunID: runID, codexCompletion: binding, threadKind: .agent,
                    ownedSessionID: peer.map { ContactThread.session(owner: $0.id, conversation: row.conversationID) })
                let incomingTurn = request.turn(dataRoot: dataRoot)
                let admitted = try await TurnAdmission.admittedRun(turn: incomingTurn,
                    arrival: request.arrival(retainedReply != nil ? .saved : .shown), dataRoot: dataRoot, waitForCapacity: true) { turn in
                    (try await request.chat(on: client, holding: turn), turn)
                }
                if notice == nil, case .ran(let (response, _)) = admitted {
                    _ = try store.update(id: row.id, operationID: row.operationID) { $0.deliveryRunID = response.runId }
                }
                return admitted
            }
        } catch {
            if notice != nil {
                FileHandle.standardError.write(Data(("AgentConversationContinuation: delegation notice turn "
                    + "\(deliveryID) interrupted; not rerun: \(error.localizedDescription)\n").utf8))
            } else { try attention(row, "Reply handling was interrupted: " + error.localizedDescription
                + ". The peer reply is retained; no message was repeated.", receipt: receipt) }
            throw error
        }
        if let notice {
            let cause: String?
            switch answered {
            case .delivered(let result, _), .settled(let result?):
                cause = result.status == "completed" || result.status == "steered" ? nil
                    : "Notice delivery is \(result.status) via \(result.delivery)." + (result.reason.map { " " + $0 } ?? "")
            case .held:
                cause = "Notice handling is in progress, of unknown outcome, or claimed with other content; no second turn was started."
            case .settled(nil):
                cause = "The notice has no retained delivery verdict; its outcome is unknown."
            }
            if let cause {
                throw NSError(domain: "AgentConversationContinuation.notice", code: 1, userInfo: [NSLocalizedDescriptionKey: cause])
            }
            return try told(row, notice)
        }
        switch answered {
        case .held:
            try attention(row, "Reply handling was interrupted. The original reply is retained; no second turn or message was started.", receipt: receipt)
        case .settled(let result?) where result.status == "steered":
            try await finish(row, delivered: true, runID: nil, sessionID: session)
        case .settled(let result):
            try await finish(row, delivered: result?.status == "completed" || result?.status == "sent_unconfirmed", runID: row.deliveryRunID,
                sessionID: session,
                       sentUnconfirmed: result?.status == "sent_unconfirmed")
        case .delivered(let result, let runID):
            try await finish(row, delivered: result.status == "completed" || result.status == "sent_unconfirmed", runID: runID, sessionID: session,
                       sentUnconfirmed: result.status == "sent_unconfirmed")
        }
    }

    enum Answered {
        case delivered(AgentBridgeCompletionDelivery, runID: String)
        case settled(AgentBridgeCompletionDelivery?)
        case held
    }
    struct NotStarted: Error {}

    func answer(_ deliveryID: String, digest: String, session: String, route: AgentBridgeCompletionRoute, principal: String,
                runID: String? = nil, start: () throws -> Void = {},
                run: (_ runID: String, _ binding: CodexCompletionTranscriptBinding) async throws
                    -> TurnAdmission.Admitted<(ChatResponse, Turn)>)
        async throws -> Answered {
        let runID = runID ?? CausalTransitionEvidence.opaqueIdentity(deliveryID)
        let response: ChatResponse
        let turn: Turn
        switch try await lifecycle.claim(deliveryId: deliveryID, requestDigest: digest, sessionId: session, responseRunId: runID,
                                        route: route, principal: principal, source: principal) {
        case .cached(let cached):
            response = cached
            turn = TurnRequest(message: cached.output, sessionID: cached.sessionId, surface: route.surface,
                envelope: .native("completion.delivery"), pinnedRunID: cached.runId).turn(dataRoot: dataRoot)
        case .settled(let result): return .settled(result)
        case .inProgress, .outcomeUnknown, .conflict: return .held
        case .start:
            var enteredRun = false
            do {
                try start()
                enteredRun = true
                let admitted = try await run(runID, CodexCompletionTranscriptBinding(deliveryId: deliveryID, requestDigest: digest,
                    model: "", reasoningEffort: nil))
                let produced: (ChatResponse, Turn)
                switch admitted {
                case .ran(let ran): produced = ran
                case .steered(let steered):
                    let read = AgentBridgeCompletionDelivery(status: "steered", surface: route.surface, delivery: "read_in_turn:" + steered.turnID,
                        artifactCount: 0, attempts: 0, reason: "The agent's turn in progress read it; that turn's reply answers it.")
                    try await lifecycle.recordDelivery(read, deliveryId: deliveryID, requestDigest: digest)
                    return .settled(read)
                }
                response = produced.0
                turn = produced.1
                try await lifecycle.cacheResponse(response, deliveryId: deliveryID, requestDigest: digest)
            } catch {
                if !enteredRun || error is TurnAdmission.Full || error is NotStarted {
                    try await lifecycle.markNotStarted(deliveryId: deliveryID, requestDigest: digest,
                        detail: "Continuation did not start: " + error.localizedDescription)
                } else {
                    try await lifecycle.markOutcomeUnknown(deliveryId: deliveryID, requestDigest: digest,
                        detail: "Resident continuation interrupted; never rerun automatically: " + error.localizedDescription)
                }
                throw error
            }
        }
        return .delivered(await AgentBridgeCompletionRouter.deliverAnswer(turn: turn, deliveryId: deliveryID, requestDigest: digest,
            text: ChatResponse.answerOnly(response.output, workingCommentaryCharacters: response.workingCommentaryCharacters),
            attachments: response.attachments ?? [], route: route, client: try engine.resolve().chatClient(profile: .bridge),
            sender: completionSender, lifecycle: lifecycle), runID: response.runId)
    }

    private func repairNotice(_ row: AgentConversationRecord, _ notice: AgentConversationNotice, cause: String) async throws {
        try await RepairOwed.owe(ExperienceStore.at(dataRoot),
            id: "contact-notice:" + row.operationID + ":" + notice.event, kind: .message,
            operation: "contact.notice:" + row.operationID + ":" + notice.event, owner: row.agent,
            words: "The retained notice could not be delivered: " + cause,
            lever: "Repair this notice's delivery evidence; its reply read remains independent.")
        try told(row, notice)
    }

    private func told(_ row: AgentConversationRecord, _ notice: AgentConversationNotice) throws {
        _ = try store.update(id: row.id, operationID: row.operationID, touch: false) {
            if $0.notice == notice { $0.notice = nil }
        }
    }


    private func settleShownInline(_ row: AgentConversationRecord) async throws {
        let deliveryID = "agent-conversation:" + row.operationID
        if let owed = try await lifecycle.reconciliationRows().first(where: {
            $0.id == deliveryID && ($0.status == "owed" || $0.status == "sent_unconfirmed")
        }) {
            try await lifecycle.recordDelivery(.init(status: "completed", surface: row.sourceSurface, delivery: "shown_inline",
                artifactCount: 0, attempts: 0, reason: "The waiting call showed the reply."), deliveryId: deliveryID, requestDigest: owed.digest)
        }
        _ = try store.update(id: row.id, operationID: row.operationID, touch: false) {
            guard $0.deliveryState == "delivering" || $0.automaticRead else { return }
            $0.deliveryState = "delivered"; $0.automaticRead = false; $0.nextReadAt = nil
        }
    }

    func finish(_ row: AgentConversationRecord, delivered: Bool, runID: String?, sessionID: String, sentUnconfirmed: Bool = false) async throws {
        _ = try store.update(id: row.id, operationID: row.operationID) {
            $0.phase = delivered && !$0.peerRefused ? "ready" : "attention"
            $0.deliveryState = sentUnconfirmed ? "sent_unconfirmed" : delivered ? "delivered" : "attention"
            $0.deliveryRunID = runID; $0.automaticRead = false; $0.nextReadAt = nil
        }
        if delivered, let runID {
            try await TurnRunner.settleReplyCheckpoint(dataRoot: dataRoot,
                sessionId: sessionID, runId: runID, verdict: sentUnconfirmed ? "sent_unconfirmed" : "completed")
        }
    }

    func attention(_ row: AgentConversationRecord, _ detail: String, receipt: JSONValue? = nil) throws {
        _ = try store.update(id: row.id, operationID: row.operationID) {
            $0.phase = "attention"; $0.automaticRead = false; $0.nextReadAt = nil
            if let receipt { $0.receipt = AgentConversationStore.cacheReceipt(receipt) }
            if case .object(var fields)? = $0.receipt {
                fields["conversation_attention"] = .string(detail)
                $0.receipt = AgentConversationStore.cacheReceipt(.object(fields))
            } else { $0.receipt = .object(["status": .string("attention"), "detail": .string(detail)]) }
            $0.deliveryState = detail
        }
    }

    private func readReply(input: [String: JSONValue], row: AgentConversationRecord, peer: AgentPeerContact) async throws -> JSONValue {
        let tools = try engine.resolve().bridgeToolDispatchClient(fileAccess: "read_only", verifiedSessionId: row.scopeSessionID,
            conversation: AgentConversationContext().internalRead)
        var turn = Turn(dataRoot: dataRoot, session: row.scopeSessionID)
        turn.verifiedSessionID = row.scopeSessionID
        turn.envelope = .native("contact.reply.read")
        let invocation = ChatToolInvocation()
        let first = try await tools.dispatch(tool: "agent_read", input: input, surface: "chat", turn: turn, invocation: invocation)
        guard peer.transport == .nativeAgent, case .object(var fields) = first,
              case .object(var evidence)? = fields["remote_evidence"],
              var body = fields["reply"]?.nonblankString else { return first }
        for _ in 0..<3 where evidence["has_more"] == .bool(true) {
            try Task.checkCancellation()
            guard let offset = evidence["next_offset"] else { break }
            var page = input; page["offset"] = offset
            let next = try await tools.dispatch(tool: "agent_read", input: page, surface: "chat", turn: turn, invocation: invocation)
            guard case .object(let nextFields) = next,
                  nextFields["status"] == fields["status"],
                  let addition = nextFields["reply"]?.nonblankString,
                  case .object(let nextEvidence)? = nextFields["remote_evidence"],
                  nextEvidence["next_offset"] != offset else { break }
            body += addition; evidence = nextEvidence
        }
        evidence["reply"] = nil
        fields["reply"] = .string(body); fields["remote_evidence"] = .object(evidence)
        return .object(fields)
    }

    private func incomingText(_ receipt: JSONValue, peer: AgentPeerContact, label: String, retainedText: String? = nil) -> String {
        guard case .object(let fields) = receipt else { return "Status for \(peer.name): unreadable receipt." }
        let answer = AgentConversationExchange.answer(fields).text
        let retained = answer != nil || fields["reply_location"]?.objectValue != nil ? retainedText : nil
        guard let body = retained.flatMap({ JSONValue.string($0).nonblankString }) ?? answer else {
            let status = (fields["status"] ?? fields["state"])?.nonblankString ?? "unknown"
            let detail = fields["detail"]?.nonblankString.map { " " + $0 } ?? ""
            if fields["reason"] == .string("runtime_restarted") {
                return "Runtime status for \(peer.name): \(status) after restart, no reply text." + detail
            }
            return "Status from \(peer.name): \(status), no reply text." + detail
        }
        var message = AgentBridgeSurface.contactLines(name: peer.name, id: peer.id, conversation: label, answering: true,
            trusted: PeerTrust.ownerTrusts("peer:" + peer.id, dataRoot: dataRoot))
        message += AgentBridgeSurface.quotingImpersonation(body)
        let remoteHasMore: Bool = if case .object(let evidence)? = fields["remote_evidence"] {
            evidence["has_more"] == .bool(true)
        } else { false }
        let status = (fields["status"] ?? fields["state"])?.nonblankString
        if let status, ["outcome_unknown", "failed", "stopped"].contains(status) {
            message += "\n[\(peer.name)'s answer may be incomplete: \(status)." + (fields["detail"]?.nonblankString.map { " " + $0 } ?? "") + "]"
        }
        if remoteHasMore {
            message += "\n[Only the first part of this reply is available here. Read the remainder from this conversation before treating it as a full answer.]"
        }
        return message
    }

}
