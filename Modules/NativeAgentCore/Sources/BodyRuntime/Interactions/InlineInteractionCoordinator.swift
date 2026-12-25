import MacNerves
import SenseCore
import Foundation
import Synchronization
import DeskCore
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `InlineInteractionCoordinator.swift` | Transcript CAS owns answers; asks are matters born with origin doors and verified answers settle decide; an answered card whose continuation failed reads as went wrong until it continues |
@MainActor
public final class InlineInteractionCoordinator {
    nonisolated let dataRoot: URL
    nonisolated let telegramFiler = Mutex<TelegramApprovalFiler?>(nil)

    nonisolated func telegramDoor() throws -> Door? {
        guard telegramFiler.withLock({ $0 != nil }), let owner = try ApprovalChatCards.ownerDM(dataRoot: dataRoot) else { return nil }
        return .telegram(chat: String(owner), thread: nil)
    }
    private let traceBus: TurnTraceBus
    let engine: NativeAgentEngine.Reference
    public let platform: any InlineInteractionPlatformPort
    var presentedPanes: [String: String] = [:]
    var grantWatches: [String: (id: String, sessionID: String)] = [:]
    var refreshers: [String: @MainActor () async -> Void] = [:]
    var generation: UUID?
    var wake: AsyncStream<Void>.Continuation?

    nonisolated init(dataRoot: URL, engine: NativeAgentEngine.Reference, platform: any InlineInteractionPlatformPort) {
        self.dataRoot = dataRoot
        self.traceBus = makeChatTurnTraceBus(dataRoot: dataRoot)
        self.engine = engine
        self.platform = platform
    }

    func serves(dataRoot root: URL) -> Bool {
        root.standardizedFileURL.resolvingSymlinksInPath().path == dataRoot.standardizedFileURL.resolvingSymlinksInPath().path
    }

    @discardableResult
    func fileMatter(_ card: InlineInteraction, sessionID: String, descriptor control: InlineInteractionDescriptor,
                    readOrigin: @MainActor () async throws -> TurnEnvelope?) async throws -> ForPerson.Filed {
        guard !card.id.hasPrefix("unavailable:") else { throw ResolveError.notFound }
        let model = await sensing(InlineCards.model(card, descriptor: control), card, control: control)
        let owner = ForPerson.at(dataRoot)
        let existing = try await owner.matter("interaction:" + card.id)
        guard !card.state.isUnknown || existing != nil else { return .unchanged }
        guard model.needsAttention || existing != nil else { return .unchanged }
        let continuationFailed = card.continuationFailure != nil
        let unfinished = continuationFailed || existing.map(ForPerson.unfinished) == true
            && (card.continuation?.state == .claimed || card.continuation?.state == .replaying)
        let origin = try await readOrigin()
        let thread: Door?
        if origin?.senderIsNotOwner != true, let route = origin?.replyRoute, route.surface == "telegram" || route.surface == "slack" {
            guard let destination = route.destinationId, !destination.isEmpty else {
                throw ToolFailureError("The request has no origin destination; repair its transcript route.", effects: .none, owner: "interaction")
            }
            thread = route.surface == "telegram" ? .telegram(chat: destination, thread: route.threadId)
                : .slack(channel: destination, thread: route.threadId)
        } else { thread = nil }
        let doors = try await Task.detached(priority: .userInitiated) {
            try Door.asking(thread: thread, unless: sessionID, dataRoot: self.dataRoot, telegramDoor: self.telegramDoor)
        }.value
        let id: [String: PartFace.Value] = ["id": .string(card.id)]
        let picks = !unfinished && (card.kind == .choose || card.kind == .modelChoice) ? card.options : []
        let mac = ["mac"]
        let providerEntry = model.needsAttention && !unfinished && control.control == .providerAPIKey
        var answers: [PartFace.Action] = picks.enumerated().map { index, option in
            .init(id: "interaction_choice_\(index)", label: NativeAppSecretRedactor.redactText(option.label),
                  doors: option.id == "__save_for_group__" ? mac : nil, call: .init("card.answer", id.merging(["choice": .string(option.id)]) { $1 }))
        }
        if providerEntry {
            answers.append(.init(id: "act", label: "Enter on Mac", role: .primary, doors: mac,
                call: .init("provider.sign_in", ["provider": .string(control.target)])))
        } else if picks.isEmpty, model.fields.isEmpty, control.isActionable, card.state.isOpen {
            let restart = card.kind == .permission && card.state == .running && model.restartNote != nil
            answers.append(.init(id: "answer", label: model.primaryLabel, role: .primary, doors: mac,
                call: .init("card.answer", restart ? id.merging(["choice": .string("restart")]) { $1 } : id)))
            if restart { answers.append(.init(id: "again", label: "Go through again", doors: mac, call: .init("card.answer", id))) }
        }
        if continuationFailed || (!providerEntry && model.canRetry && model.fields.isEmpty && [.failed, .stopped].contains(model.state)) {
            answers.append(.init(id: "try_again", label: "Try again", role: .primary, doors: mac, call: .init("card.try_again", id)))
        }
        let form: Matter.Form = card.state.isUnknown ? .words
            : unfinished ? .wentWrong : model.needsAttention ? .ask : .done
        let matter = Matter(id: "interaction:" + card.id, form: form,
            from: InlineInteractionDelivery.source,
            title: NativeAppSecretRedactor.redactText(card.title),
            summary: NativeAppSecretRedactor.redactText(model.words),
            symbol: "hand.raised.fill", badge: "REQUEST", open: "card:" + card.id,
            choices: !model.needsAttention ? [] : unfinished ? answers : answers + (providerEntry ? [] : [
                .init(id: "act", label: "Open request", doors: mac, call: .init("inbox.open_on_mac", ["id": .string("interaction:" + card.id)]),
                      aside: answers.isEmpty ? nil : true),
            ]) + [
                .init(id: "reject", label: "Not now", role: .destructive, call: .init("card.not_now", id)),
            ],
            evidence: [.init(source: Matter.messages(sessionID), id: card.id)],
            artifacts: (card.grant.map { [.init(source: Matter.grants, id: $0)] } ?? [])
                + (card.pairingPhone.map { [.init(source: Matter.phones, id: $0)] } ?? []), requested: true)
        if let existing, [.archived, .dismissed].contains(ForPerson.reading(existing)) {
            return try await owner.updateFace(matter)
        }
        return try await owner.tell(matter, doors: doors)
    }
    public enum ReplayOutcome: Sendable {
        case dispatched(String?)
        case failed(String)
    }
    var resumesInFlight: [String: Task<JSONValue?, Never>] = [:]
    var waitingHosts: Set<String> = []
    var replayedResumeRunIds: Set<String> = []
    var begunHere: Set<String> = []
    private var grantsAnswering: Set<String> = []
    public typealias ResolveError = TurnRunner.InlineInteractionResolveError
    private var loggedReadFailures: Set<String> = []

    struct SavedCard: Sendable {
        let card: Result<InlineInteraction?, any Error>
        let origin: Result<Origin?, any Error>
    }

    struct Origin: Sendable {
        let envelope: TurnEnvelope
        let raisingReceipt: String?
    }

    private func read<Chosen: Sendable>(
        _ sessionID: String, _ choose: @escaping @Sendable (_ read: StandingTranscripts.Saved, _ lifeID: String) throws -> Chosen
    ) async throws -> Chosen {
        do {
            let file = Self.path(sessionID, dataRoot)
            let read = try await Task.detached(priority: .userInitiated) { [dataRoot] in
                let lifeID = try DataRootLife.current(in: dataRoot)
                return try choose(await StandingTranscripts.saved(at: file), lifeID)
            }.value
            loggedReadFailures.remove(sessionID)
            return read
        } catch {
            if loggedReadFailures.insert(sessionID).inserted {
                nativeLog("[interaction] transcript read failed for \(sessionID): \(error)")
            }
            throw error
        }
    }

    func savedCard(_ id: String, sessionID: String) async throws -> SavedCard {
        try await read(sessionID) { read, lifeID in
            func matches(_ row: HistoryChatMessage) -> Bool { row.isCard && row.row.interactionID == id }
            guard let first = read.rows.firstIndex(where: matches) else {
                if let unread = read.cardMayBeUnread { throw unread }
                return SavedCard(card: .success(nil), origin: .success(nil))
            }
            func checked(_ index: Int) throws -> (card: InlineInteraction?, metadata: [String: JSONValue]) {
                let row = try read.rows[index].opened()
                return (try TurnRunner.checkedInlineInteraction(in: .object(row), lifeID: lifeID), JSONValue.objectOrEmpty(row["metadata"]))
            }
            let saved = Result { try checked(first) }
            return SavedCard(card: saved.map { $0.card }, origin: Result {
                let metadata: [String: JSONValue]
                if let last = read.rows[(first + 1)...].lastIndex(where: matches) { metadata = try checked(last).metadata }
                else { metadata = try saved.get().metadata }
                return TurnEnvelope.fromPersistedMetadata(metadata["envelope"]).map {
                    Origin(envelope: $0, raisingReceipt: metadata["raisingDispatchReceiptId"]?.stringValue)
                }
            })
        }
    }

    public func interaction(
        id: String,
        sessionID: String) async throws -> InlineInteraction? {
        try await savedCard(id, sessionID: sessionID).card.get()
    }
    public func checkedInteractionsByRow(
        sessionID: String) async -> Result<[(rowID: String, interaction: InlineInteraction)], any Error> {
        do {
            return .success(try await read(sessionID) { read, lifeID in
                Self.interactionsByRow(in: try read.rows.filter(\.isCard).map { .object(try $0.opened()) }, lifeID: lifeID)
            })
        } catch {
            return .failure(error)
        }
    }
    public nonisolated static func interactionsByRow(
        in rows: [JSONValue], lifeID: String? = nil
    ) -> [(rowID: String, interaction: InlineInteraction)] {
        return rows.compactMap { row in
            guard case .object(let object) = row,
                  case .string(let rowID)? = object["id"]
            else { return nil }
            do {
                guard let interaction = try TurnRunner.checkedInlineInteraction(in: row, lifeID: lifeID)
                else { return nil }
                return (rowID, interaction)
            } catch {
                return (rowID, unavailableInteraction(rowID: rowID, error: error))
            }
        }
    }
    public nonisolated static func unavailableInteraction(rowID: String, error: any Error) -> InlineInteraction {
        InlineInteraction(id: "unavailable:" + rowID,
            kind: .unknown, target: "", title: "Saved request unavailable",
            why: TurnSecretRedactor.redactText(error.localizedDescription),
            primaryActionLabel: "", declineConsequence: "",
            state: .unknown("unavailable"), createdAt: .distantPast)
    }
    public nonisolated static func descriptor(
        for interaction: InlineInteraction,
        dataRoot: URL
    ) async -> InlineInteractionDescriptor {
        await Task.detached(priority: .userInitiated) {
            InlineInteractionRegistry.descriptor(kind: interaction.kind, target: interaction.target,
                additionalTargets: interaction.additionalTargets, dataRoot: dataRoot)
        }.value
    }
    public func waitForAnswer(_ interaction: InlineInteraction, tool: String, input: [String: JSONValue],
                                     sessionID: String, turn: Turn,
                                     invocation: ChatToolInvocation, deadlines: OperationDeadlines) async -> JSONValue {
        guard serves(dataRoot: turn.dataRoot) else {
            return .object(["status": .string("failed"), "reason": .string("card_unavailable"), "effects": .string("none"),
                "detail": .string("That turn belongs to another app data root.")])
        }
        waitingHosts.insert(interaction.id)
        let result: JSONValue
        do {
            result = try await waitForAnswerBody(interaction, tool: tool, input: input,
                                                sessionID: sessionID, turn: turn,
                                                invocation: invocation, deadlines: deadlines)
        } catch {
            result = .object(["status": .string("failed"), "reason": .string("card_unavailable"),
                "detail": .string(TurnSecretRedactor.redactText(error.localizedDescription))])
        }
        await settle { @MainActor [self] in _ = waitingHosts.remove(interaction.id) }
        return result
    }
    private func waitForAnswerBody(
        _ interaction: InlineInteraction, tool: String, input: [String: JSONValue], sessionID: String, turn: Turn,
        invocation: ChatToolInvocation, deadlines: OperationDeadlines
    ) async throws -> JSONValue {
        let (changes, feed) = AsyncStream<Void>.makeStream()
        let observation = InlineInteractionDelivery.observeChanges(dataRoot: dataRoot) { changedSession in
            if changedSession == sessionID { feed.yield(()) }
        }
        defer {
            NotificationCenter.default.removeObserver(observation)
            feed.finish()
        }
        let blocked = InlineInteractionNeed.blocksTurn(interaction)
            && ToolNameAliases.ranTool(tool, input: input) != InlineInteractionWire.toolName
        let arguments = try? JSONValue.object(input).serialize(pretty: false)
        guard !blocked || arguments.map({
            TurnRunner.redactedPersistedToolInput(tool: tool, json: $0, turn: turn) == $0
        }) == true else {
            return .object(["status": .string("failed"), "reason": .string("invalid_args"), "effects": .string("none"),
                "detail": .string("""
                    This card holds the turn and replays the call once answered, and the call's arguments would not be saved whole: they carry a \
                    secret or run past 4,000 characters. Nothing was asked; call again with no secret in the arguments and under that length.
                    """)])
        }
        guard let raised = await raise(interaction, sessionID: sessionID, resumable: InlineInteractionNeed.blocksTurn(interaction),
            toolName: blocked ? tool : nil, toolArgumentsJSON: blocked ? arguments : nil,
            toolCallId: blocked ? UUID().uuidString : nil,
            requestingTool: tool,
            origin: TurnEnvelope.current(turn: turn, surface: turn.envelope?.surface ?? "chat"), turn: turn) else {
            return .object(["status": .string("failed"), "reason": .string("card_unavailable"),
                "detail": .string("The card could not be saved; nothing was answered.")])
        }
        if raised.id != interaction.id || !InlineInteractionNeed.blocksTurn(raised) {
            return InlineInteractionNeed.envelope(invocation: invocation, raised)
        }
        func askedAgain(_ card: InlineInteraction) -> Bool { card.continuation?.askedBy != raised.continuation?.askedBy }
        func answer() async throws -> InlineInteraction? {
            guard let current = try await self.interaction(id: raised.id, sessionID: sessionID) else { return nil }
            return askedAgain(current) || (current.state.isTerminal && current.state.failureReason == nil) ? current : nil
        }
        let current: InlineInteraction? = try await deadlines.withHumanWait {
            if let result = try await answer() { return result }
            for await _ in changes {
                if let result = try await answer() { return result }
            }
            return InlineInteraction?.none
        }
        var taken = current
        if taken == nil { taken = try await self.interaction(id: raised.id, sessionID: sessionID) }
        if let taken, askedAgain(taken) {
            waitingHosts.remove(raised.id)
            if taken.state.isTerminal { await resumeOnce(taken, sessionID: sessionID, turn: nil) }
            var gone = taken
            gone.state = .superseded
            return .object(TurnRunner.inlineInteractionReceiptFields(gone).merging(["effects": .string("none")]) { $1 })
        }
        guard let current, !Task.isCancelled else {
            try await invalidateContinuation(id: raised.id, sessionID: sessionID, dataRoot: turn.dataRoot, to: .stopped)
            return .object(["status": .string("failed"), "reason": .string("cancelled"),
                "detail": .string("The turn stopped while waiting for the card.")])
        }
        if blocked, current.state.outcome != nil {
            return await resumeUnderPeerProvenance(current, sessionID: sessionID, turn: turn)
                ?? .object(["status": .string("failed"), "reason": .string("continuation_refused"),
                    "detail": .string("The blocked call could not resume; check its card before continuing.")])
        }
        if case .superseded = current.state {
            return .object(TurnRunner.inlineInteractionReceiptFields(current).merging(["effects": .string("none")]) { $1 })
        }
        let queued = await AgentScreen.resume(card: current.id, decision: current.state.outcome != nil ? "approved" : "declined",
            completed: current.state.outcome != nil, handOff: true, fileAccessCeiling: turn.fileAccessCeiling, dataRoot: dataRoot)
        queued.sources.forEach { turn.peerSteering?.mark(dataRoot: turn.dataRoot, peer: $0) }
        var receipt = TurnRunner.inlineInteractionReceiptFields(current)
        if case .declined = current.state { receipt["reason"] = .string("declined"); receipt["effects"] = .string("none") }
        if let choice = current.state.outcome?.selection { receipt["answer"] = .string(choice) }
        if !queued.text.isEmpty { receipt["queued_after_card"] = .string(queued.text) }
        try Task.checkCancellation()
        try await invalidateContinuation(id: raised.id, sessionID: sessionID, dataRoot: turn.dataRoot, excluding: queued.handoff)
        await MyQueue.acknowledgeCardHandoff(queued.handoff, dataRoot: dataRoot)
        return .object(receipt)
    }
    public func filePermissionRequest(_ need: InlineInteraction, sessionID: String,
        origin: TurnEnvelope, turn: Turn) async throws -> (id: String, sessionID: String) {
        guard let raised = await raise(need, sessionID: sessionID, requestingTool: "permissions.request",
                                      origin: origin, turn: turn) else {
            throw NSError(domain: "PermissionCard", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The permission card could not be saved; no card is up."])
        }
        return (raised.id, sessionID)
    }

    @discardableResult
    public func raise(
        _ interaction: InlineInteraction,
        sessionID: String,
        resumable: Bool = true,
        toolName: String? = nil,
        toolArgumentsJSON: String? = nil,
        toolCallId: String? = nil,
        requestingTool: String? = nil,
        origin: TurnEnvelope,
        turn: Turn) async -> InlineInteraction? {
        var interaction = interaction
        if interaction.kind == .modelChoice, interaction.modelAtStart == nil {
            do { interaction.modelAtStart = try await selectionForReturn(interaction) ?? "" }
            catch { nativeLog("[interaction] model baseline unavailable for \(interaction.id): \(error)") }
        }
        let stamped: InlineInteraction
        var changed: Bool
        do {
            let filed = try await TurnRunner.fileInlineInteraction(
                interaction, sessionID: sessionID, resumable: resumable,
                toolName: toolName, toolArgumentsJSON: toolArgumentsJSON, toolCallId: toolCallId,
                requestingTool: requestingTool, origin: origin, dataRoot: dataRoot, turn: turn)
            stamped = filed.card
            changed = filed.changed
        } catch is CancellationError { return nil }
        catch {
            nativeLog("[interaction] request %@ could not be filed: %@", interaction.id, TurnSecretRedactor.redactText(error.localizedDescription))
            return nil
        }
        do {
            let descriptor = await Self.descriptor(for: stamped, dataRoot: dataRoot)
            let matter = try await fileMatter(stamped, sessionID: sessionID, descriptor: descriptor) {
                try await self.originEnvelope(of: stamped.id, sessionID: sessionID)
            }
            changed = changed || matter == .born || matter == .refreshed
        }
        catch {
            nativeLog("[interaction] the Inbox row of \(stamped.id) follows from its saved request; not filed yet: \(error)")
            changed = true
        }
        guard changed else { return stamped }
        await ApprovalChatCards.publishInteractionChange(id: stamped.id, sessionID: sessionID, dataRoot: dataRoot)
        InlineInteractionDelivery.notify(sessionID: sessionID, dataRoot: dataRoot)
        ChatTurnCompleted.post(sessionID: sessionID)
        return stamped
    }
    @discardableResult
    public func begin(
        id: String,
        sessionID: String,
        expectedRevision: Int? = nil,
        byAgent: Bool = false) async throws -> InlineInteraction {
        try await refuseAgentOnUsersCard(id, byAgent: byAgent)
        var current = try await require(id: id, sessionID: sessionID)
        try checkRevision(current, expectedRevision)
        if current.continuation?.state == .stopped {
            guard !byAgent else { throw ResolveError.alreadySettled("stopped") }
            current = try await continuingStopped(current)
        }
        switch current.state {
        case .pending, .failed, .stopped:
            break
        default:
            throw ResolveError.alreadySettled(current.state.name)
        }
        let descriptor = await Self.descriptor(for: current, dataRoot: dataRoot)
        guard descriptor.isActionable else {
            throw ResolveError.noControl(
                descriptor.unavailableReason ?? "No control for \(current.target)."
            )
        }
        let running = current.running()
        begunHere.insert(running.id)
        try await persist(
            running, sessionID: sessionID, ifRevision: current.revision)
        return running
    }
    @discardableResult
    public func complete(
        id: String,
        sessionID: String,
        selection: String? = nil,
        scope: InlineInteraction.Scope? = nil,
        expectedRevision: Int? = nil,
        attribution: String? = nil,
        setupError: String? = nil,
        note: String? = nil,
        byAgent: Bool = false,
        door: String? = nil,
        turn: Turn?) async throws -> InlineInteraction {
        try await refuseAgentOnUsersCard(id, byAgent: byAgent)
        if byAgent { PersonParkedCalls.agentAnswered(id, dataRoot: dataRoot) }
        let current = try await require(id: id, sessionID: sessionID)
        try checkRevision(current, expectedRevision)
        guard current.state.isOpen else {
            throw ResolveError.alreadySettled(current.state.name)
        }
        var verification: Verification
        if let setupError {
            verification = .failure(setupError)
        } else {
            verification = await verify(
                current, selection: selection, scope: scope)
        }
        if case .success(var outcome) = verification, let note, !note.isEmpty {
            outcome.summary += " \u{00B7} \(note)"
            verification = .success(outcome)
        }
        return try await finish(current, verification: verification, sessionID: sessionID,
                                attribution: attribution, continuesStopped: !byAgent, door: byAgent ? "agent" : door, turn: turn)
    }
    func continuingStopped(_ card: InlineInteraction) async throws -> InlineInteraction {
        guard card.continuation?.state == .stopped else { return card }
        guard var next = card.continuation else { return card }
        var card = card
        next.mode = .continueTurn
        next.state = .waiting
        next.resumedByTurnId = nil
        next.lifeID = try await Task.detached { try DataRootLife.current(in: self.dataRoot) }.value
        card.continuation = next
        return card
    }
    func finish(
        _ current: InlineInteraction, verification: Verification, sessionID: String,
        attribution: String? = nil, continuesStopped: Bool, door: String? = nil, turn: Turn?) async throws -> InlineInteraction {
        switch verification {
        case .failure(let reason):
            return try await persist(
                current.failed(reason: String(TurnSecretRedactor.redactText(reason).prefix(1_000))),
                sessionID: sessionID, ifRevision: current.revision)
        case .success(let outcome):
            var stamped = outcome
            if let attribution = attribution?.trimmingCharacters(in: .whitespacesAndNewlines),
               !attribution.isEmpty {
                stamped.summary = stamped.summary.isEmpty
                    ? attribution
                    : "\(stamped.summary) \u{2014} \(attribution)"
            }
            let settled = try await persist(
                try await continuesStopped ? continuingStopped(current.settled(stamped)) : current.settled(stamped),
                sessionID: sessionID, ifRevision: current.revision)
            traceSettled(settled, sessionID: sessionID, by: door ?? "person")
            try await settleMatter(settled.id, evidence: .init(source: door == "agent" ? "agent" : Matter.messages(sessionID), id: settled.id))
            await resumeOnce(settled, sessionID: sessionID, turn: turn)
            await releaseAfterCardWithoutContinuation(settled)
            await everyAsking(of: settled) { card, session in
                _ = await self.completeIfVerified(id: card, sessionID: session, includeRetryable: true, checkMail: false)
            }
            return settled
        }
    }
    @discardableResult
    public func decline(
        id: String,
        sessionID: String,
        expectedRevision: Int? = nil,
        resume: Bool = true,
        byAgent: Bool = false,
        door: String? = nil,
        turn: Turn?) async throws -> InlineInteraction {
        let current = try await require(id: id, sessionID: sessionID)
        try checkRevision(current, expectedRevision)
        guard current.state.isOpen || current.state.isRetryable || current.continuation?.state == .stopped else {
            throw ResolveError.alreadySettled(current.state.name)
        }
        var declined = current.declined()
        if !resume || current.continuation?.state == .stopped { declined.continuation?.state = .invalidated }
        declined = try await persist(declined, sessionID: sessionID, ifRevision: current.revision)
        traceSettled(declined, sessionID: sessionID, by: byAgent ? "agent" : door ?? "person")
        try await settleMatter(declined.id, evidence: resume && !byAgent ? .init(source: Matter.messages(sessionID), id: declined.id) : nil,
            reason: resume ? .cancelled : .expired)
        if resume { await resumeOnce(declined, sessionID: sessionID, turn: turn) }
        await releaseAfterCardWithoutContinuation(declined)
        if !byAgent {
            await everyAsking(of: declined) { card, session in
                _ = try await self.decline(id: card, sessionID: session, resume: resume, door: door, turn: nil)
            }
        }
        return declined
    }

    private func everyAsking(of answered: InlineInteraction, _ answer: @MainActor (_ card: String, _ session: String) async throws -> Void) async {
        guard let grant = answered.grant, grantsAnswering.insert(grant).inserted else { return }
        defer { grantsAnswering.remove(grant) }
        do {
            for open in try await platform.openInteractionCards() where open.id != answered.id {
                do {
                    guard let card = try await interaction(id: open.id, sessionID: open.sessionID), card.grant == grant,
                          card.state.isOpen || card.state.isRetryable else { continue }
                    try await answer(open.id, open.sessionID)
                } catch { recordControlFailure(open.id, error: error) }
            }
        } catch { recordControlFailure(answered.id, error: error) }
    }

    func releaseAfterCardWithoutContinuation(_ card: InlineInteraction, excluding handoff: [MyQueue.Entry] = []) async {
        if let state = card.continuation?.state, [.waiting, .claimed, .replaying].contains(state) { return }
        guard card.state.outcome != nil || card.state == .declined else { return }
        _ = await AgentScreen.resume(card: card.id, decision: card.state.outcome != nil ? "approved" : "declined",
            completed: card.state.outcome != nil, handOff: false, excluding: handoff, dataRoot: dataRoot)
    }

    private func traceSettled(_ card: InlineInteraction, sessionID: String, by: String) {
        let ids = [card.id] + (card.receiptIDs ?? []).filter { !$0.isEmpty && $0 != card.id }
        for receipt in ids { traceSettled(card, receipt: receipt, sessionID: sessionID, by: by) }
    }

    private func traceSettled(_ card: InlineInteraction, receipt: String, sessionID: String, by: String) {
        let at = card.settledAt ?? Date()
        var answered: [String: JSONValue] = ["interaction_id": .string(card.id), "state": .string(card.state.name),
            "by": .string(by), "at": .string(NativeTimestampFormat.plainZulu(at))]
        if let outcome = card.state.outcome {
            answered["answer"] = outcome.selection.map(JSONValue.string)
            answered["label"] = card.options.first { $0.id == outcome.selection }.map { JSONValue.string($0.label) }
            answered["summary"] = .string(outcome.summary)
        }
        answered["origin_turn_id"] = card.continuation?.originTurnId.map(JSONValue.string)
        let row: [String: JSONValue] = ["id": .string(receipt), "source": .string("detail"), "action": .string(InlineInteractionWire.toolName),
            "preview": .bool(false), "status": .string(card.state.name), "resultReceipt": .object(answered)]
        TurnTraceBus.fire(TurnTraceEvent(kind: "tool.dispatch", title: InlineInteractionWire.toolName, status: card.state.name,
            payload: .object(["name": .string(InlineInteractionWire.toolName), "phase": .string("end"), "args": .string("{}"),
                "status": .string(card.state.name), "receipt": .object(row)]),
            id: receipt, createdAt: NativeTimestampFormat.plainZulu(at), ts: at, sessionId: sessionID, turn: nil), on: traceBus)
    }

    private func settleMatter(_ id: String, evidence: Experience.Ref?, reason: ObligationPhase.LetGo = .abandoned) async throws {
        try await settle { try await ForPerson.at(self.dataRoot).answered("interaction:" + id, evidence: evidence, letGo: reason) }
    }
    private func refuseAgentOnUsersCard(_ id: String, byAgent: Bool) async throws {
        guard byAgent, try await ApprovalChatCards.isMirroredToUser(id, dataRoot: dataRoot) else { return }
        throw ResolveError.usersCard
    }
    @discardableResult
    public func returnToPending(
        _ interaction: InlineInteraction,
        sessionID: String) async throws -> InlineInteraction {
        var reverted = interaction
        reverted.state = .pending
        reverted.revision += 1
        reverted.waitingOn = nil
        reverted.answeredGrants = nil
        try await persist(
            reverted, sessionID: sessionID,
            expecting: { current in
                guard case .running = current.state else { return false }
                return current.revision == interaction.revision
            }
        )
        return reverted
    }
    public func invalidateContinuation(
        id: String,
        sessionID: String,
        dataRoot: URL,
        to retired: InlineInteraction.Continuation.ResumeState = .invalidated,
        excluding handoff: [MyQueue.Entry] = []) async throws {
        guard serves(dataRoot: dataRoot) else {
            throw ToolFailureError("That continuation belongs to another app data root.", effects: .none)
        }
        if let owner = resumesInFlight[id] {
            owner.cancel()
            await settle { _ = await owner.value }
            return
        }
        let owner = Task<JSONValue?, Never> {
            await settle { @MainActor [self] in
                defer { resumesInFlight[id] = nil }
                let found: InlineInteraction?
                do { found = try await interaction(id: id, sessionID: sessionID) }
                catch {
                    nativeLog("[interaction] card \(id) could not be read to stop it: \(error)")
                    return nil
                }
                guard var current = found,
                      let state = current.continuation?.state,
                      state != .resumed, state != .invalidated, state != retired else { return nil }
                let revision = current.revision
                current.continuation?.state = retired
                current.revision += 1
                do {
                    try await persist(current, sessionID: sessionID, expecting: {
                        $0.revision == revision && $0.continuation?.state == state
                    })
                    if retired == .invalidated { await releaseAfterCardWithoutContinuation(current, excluding: handoff) }
                } catch { nativeLog("[interaction] stop settlement failed for \(id): \(error)") }
                return nil
            }
        }
        resumesInFlight[id] = owner
        await settle { _ = await owner.value }
    }
}
