import Foundation
import NativeAgentShared
import SenseCore
import PersistenceCore
import MindCore
import MacNerves
import NativeAgentCore
// Blueprint: | `MacChatTurnPresentationPort+Admission.swift` | Accept native chat turns, save a control handoff's message before it stops anything, so one sent again stops nothing, release Send at registration and hold a card until its turn takes it, save a continuation only onto the tail it was checked against, and publish start evidence |

public enum MacChatTurnAcceptance: Equatable, Sendable {
    case accepted(sessionId: String)
    case rejected(message: String)
}

public typealias MacChatAdmissionReceipt = (acceptance: MacChatTurnAcceptance, turn: String?)

public struct MacChatStartedTurn: Sendable {
    public let acceptance: MacChatTurnAcceptance
    public let task: Task<Void, Never>?
    public var turnId: String? = nil
}

public extension MacChatTurnPresentationPort {
    func rejectMacChatTurn(_ message: String) -> MacChatTurnAcceptance {
        presentMacChatTurn(.status(message))
        return .rejected(message: message)
    }

    @MainActor
    func startChatTurn(
        _ text: String,
        attachments: [NativeAgentShared.MultimodalAttachment],
        sessionId targetSessionId: String,
        hideUserBubble: Bool,
        requireActiveSession: Bool,
        expectedSelection: String? = nil,
        origin: ChatMessageOrigin? = nil,
        parent: Turn? = nil,
        renderer: UUID? = nil,
        inHand: InHand? = nil,
        heardTo: HeardTo? = nil,
        draftRevision: DraftRevision? = nil,
        answerIsHeard: Bool = false,
        interruptedReading: TalkPlayback.Pause? = nil,
        spokenExchange: SpokenExchange? = nil,
        cardShown: String? = nil,
        viewpoint: MessageViewpoint? = nil,
        cardAnswer: Bool = false,
        stillCurrent: (@MainActor () async throws -> String?)? = nil,
        userMessageID: String? = nil
    ) async -> MacChatStartedTurn {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else {
            let rejection = rejectMacChatTurn("Nothing to send")
            return MacChatStartedTurn(acceptance: rejection, task: nil)
        }
        guard !targetSessionId.isEmpty else {
            let rejection = rejectMacChatTurn("No active chat session. Your message was not sent.")
            return MacChatStartedTurn(acceptance: rejection, task: nil)
        }
        let userMessageID = userMessageID.flatMap { UUID(uuidString: $0) == nil ? nil : $0 } ?? UUID().uuidString
        if !hideUserBubble, origin == nil, draftRevision == nil, UserMessageIntentSignals.isControlHandoff(text) {
            return await startControlHandoff(text, in: targetSessionId, requireActiveSession: requireActiveSession,
                                             userMessageID: userMessageID, inHand: inHand, heardTo: heardTo, viewpoint: viewpoint)
        }
        let reservation = macChatTurns.reserveTurn(sessionId: targetSessionId)
        var handedOff = false
        defer {
            if !handedOff, let reservation {
                _ = macChatTurns.finishRuntime(sessionId: targetSessionId, generation: reservation)
            }
        }
        let requestTurnID = TurnTraceContext.mintTurnId()
        let continuation = parent == nil && draftRevision == nil ? await captureMacWorkContinuation(text, taskReference: requestTurnID) : nil
        let nativeOrigin: TurnEnvelope
        if let parent {
            guard let heldOrigin = parent.envelope else {
                return MacChatStartedTurn(acceptance: rejectMacChatTurn("The continuing request has no origin. Nothing was sent."), task: nil)
            }
            nativeOrigin = heldOrigin
        } else { nativeOrigin = .personOnMac("mac_ui:chat.send") }
        let ownRun: String?? = parent != nil && !hideUserBubble ? .some(UUID().uuidString) : nil
        var turn = TurnRequest(message: text, sessionID: targetSessionId, surface: "chat",
            envelope: .some(nativeOrigin), origin: .some(origin ?? parent?.origin), pinnedRunID: ownRun)
            .turn(dataRoot: macChatTurns.dataRoot, id: requestTurnID, parent: parent)
            .with(\.rows.pinnedUserMessageID, hideUserBubble ? nil : userMessageID)
        if let continuation { turn.macContinuation = continuation }
        if let renderer { turn[FacePresentationPart.self] = renderer }
        turn.rows.inHand = inHand
        turn.rows.heardTo = interruptedReading == nil ? heardTo : heardTo?.asking(userMessageID)
        turn.rows.draftRevision = draftRevision
        turn.answerIsHeard = answerIsHeard
        if let interruptedReading { turn[ReadAloud.Interruption.self] = interruptedReading }
        turn[ReadAloud.Timing.self] = ReadAloud.Timing(turn: turn, exchange: spokenExchange)
        turn.cardShown = cardShown
        turn.rows.viewpoint = hideUserBubble || cardAnswer ? nil : viewpoint?.checked(in: targetSessionId)
        let registered = ScopedWaiter()
        let arrival: TurnArrival = {
            var arrival = TurnArrival(words: trimmed, attachments: attachments, surface: "chat",
                row: hideUserBubble ? .hidden : .saved, cardAnswer: cardAnswer)
            arrival.needsOwnAnswer = inHand?.spot != nil || (inHand != nil && spokenExchange != nil)
            if !cardAnswer { arrival.registered = registered }
            return arrival
        }()
        if let rejection = await chatAdmissionRejection(targetSessionId, expectedSelection: expectedSelection,
                                                        requireActiveSession: requireActiveSession) {
            return MacChatStartedTurn(acceptance: rejection, task: nil)
        }
        var expectedTail: String?
        if let stillCurrent {
            guard reservation != nil else {
                return MacChatStartedTurn(acceptance: rejectMacChatTurn("Something newer is running in this conversation, so nothing was sent."),
                                          task: nil)
            }
            do { expectedTail = try await stillCurrent() }
            catch { return MacChatStartedTurn(acceptance: rejectMacChatTurn(error.localizedDescription), task: nil) }
        }
        if let reservation, macChatTurns.taskGenerations[targetSessionId] != reservation {
            return MacChatStartedTurn(acceptance: .rejected(message: "Chat admission was superseded"), task: nil)
        }
        let identity = MacChatTurnIdentity(sessionId: targetSessionId, turnId: requestTurnID)
        do { turn = try TurnAdmission.registerStop(turn, sessionID: targetSessionId) }
        catch { return MacChatStartedTurn(acceptance: rejectMacChatTurn(error.localizedDescription), task: nil) }
        let held = turn
        defer { if !handedOff { TurnAdmission.releaseStop(held) } }
        if !hideUserBubble {
            do {
                try await macChatClient.saveArrival(message: trimmed, sessionId: targetSessionId, surface: "chat",
                    attachments: attachments, fileAccess: "auto", awaitingConsumption: reservation == nil,
                    expectedLastMessageID: expectedTail, turn: held)
            }
            catch let standing as TurnRunner.ArrivalStands {
                return MacChatStartedTurn(acceptance: .accepted(sessionId: targetSessionId), task: nil, turnId: standing.turnID)
            }
            catch {
                return MacChatStartedTurn(acceptance: rejectMacChatTurn("Your message could not be saved, so it was not sent: "
                    + error.localizedDescription), task: nil)
            }
        }
        let card = cardAnswer ? AsyncStream<MacChatAdmissionReceipt>.makeStream(bufferingPolicy: .bufferingOldest(1)) : nil
        let report = card?.continuation
        let accepted = MacChatTurnAcceptance.accepted(sessionId: targetSessionId)
        guard let generation = reservation else {
            let task = Task { @MainActor in
                defer { registered.resume() }
                await arriveWhileWorking(text, attachments: attachments, hideUserBubble: hideUserBubble,
                                         arrival: arrival, identity: identity, turn: held, report: report)
            }
            handedOff = true
            return await started(task, card: card, registered: registered, accepted: accepted)
        }
        if let rejection = await beginMacChatTurn(identity: identity, generation: generation, turn: held) {
            return MacChatStartedTurn(acceptance: .rejected(message: rejection), task: nil)
        }
        let task = launchMacChatTurn(identity: identity, generation: generation, turn: held, report: report,
                                     onSettled: { registered.resume(); TurnAdmission.releaseStop(held) }) { [self] finish in
            do {
                let admitted = try await macChatTurns.runAdmittedTurn(sessionID: targetSessionId, arrival: arrival, turn: held) { turn in
                    try await MessageDelivery.take(turn, in: targetSessionId)
                    report?.yield((accepted, requestTurnID))
                    await runMacChatTurnBody(text, attachments: attachments, sessionId: targetSessionId, generation: generation,
                                             hideUserBubble: hideUserBubble, activityIdentity: identity, turn: turn)
                    await finish()
                }
                if case .steered(let into) = admitted {
                    report?.yield((accepted, into.turnID))
                    await settleChatTurnLifecycle(identity: identity, kind: .completed)
                }
            } catch is CancellationError {
                await settleUnrunMacStop(identity, turn: held)
            } catch {
                if report != nil { retireUnrunMacArrival(identity) }
                presentMacChatTurn(.status(error.localizedDescription))
                report?.yield((.rejected(message: error.localizedDescription), nil))
            }
        }
        handedOff = true
        return await started(task, card: card, registered: registered, accepted: accepted)
    }

    @MainActor
    private func startControlHandoff(_ text: String, in targetSessionId: String, requireActiveSession: Bool,
                                     userMessageID: String, inHand: InHand?, heardTo: HeardTo?, viewpoint: MessageViewpoint?) async -> MacChatStartedTurn {
        guard knownChatSessionIDs.contains(targetSessionId),
              !requireActiveSession || activeChatSessionId == targetSessionId else {
            return MacChatStartedTurn(
                acceptance: rejectMacChatTurn("That chat session is no longer available. Your message was not sent."),
                task: nil
            )
        }
        let activity = macChatTurns.lifecycle(for: targetSessionId)?.presentation.currentAction
        var handoffTurn = TurnRequest(message: text, sessionID: targetSessionId, surface: "chat",
            envelope: TurnEnvelope.personOnMac("mac_ui:handoff")).turn(dataRoot: macChatTurns.dataRoot)
            .with(\.rows.pinnedUserMessageID, userMessageID).with(\.rows.inHand, inHand).with(\.rows.heardTo, heardTo)
        handoffTurn.rows.viewpoint = viewpoint?.checked(in: targetSessionId)
        handoffTurn[MessageDelivery.Taken.self] = true
        do {
            _ = try await macChatClient.enqueueUserMessage(message: text, sessionId: targetSessionId, persona: nil, surface: "chat",
                                                           awaitingConsumption: false, turn: handoffTurn)
        } catch let standing as TurnRunner.ArrivalStands {
            return MacChatStartedTurn(acceptance: .accepted(sessionId: targetSessionId), task: nil, turnId: standing.turnID)
        } catch { ModuleLog.app("[chat] handoff message not saved before release: %@", error.localizedDescription) }
        await releaseControlForHandoff(sessionId: targetSessionId) {
            self.cancelICloudChatTurnForControlHandoff(sessionId: targetSessionId)
        }
        let reply = UserMessageIntentSignals.controlHandoffReply(lastActivity: activity)
        presentMacChatTurn(.status(reply))
        let task = Task { @MainActor [handoffTurn] in
            do {
                try await recordMacControlHandoff(text: text, reply: reply, sessionId: targetSessionId, turn: handoffTurn)
            } catch {
                presentMacChatTurn(.status("Control released, but the handoff could not be saved: \(error.localizedDescription)"))
            }
        }
        return MacChatStartedTurn(acceptance: .accepted(sessionId: targetSessionId), task: task)
    }

    @MainActor
    private func chatAdmissionRejection(_ targetSessionId: String, expectedSelection: String?,
                                        requireActiveSession: Bool) async -> MacChatTurnAcceptance? {
        await awaitPendingCancelFlagWrite(for: targetSessionId)
        let repairAvailable = await repairChatTurnLifecyclesIfNeeded(
            knownSessionIds: knownChatSessionIDs
        ) { identity in
            await self.readCanonicalChatTurnTerminalProof(identity: identity)
        }
        guard repairAvailable else {
            return rejectMacChatTurn(
                "Chat could not start safely because lifecycle recovery is unavailable"
            )
        }
        guard knownChatSessionIDs.contains(targetSessionId) else {
            return rejectMacChatTurn(
                "That chat session is no longer available. Your message was not sent."
            )
        }
        if let expected = expectedSelection ?? (requireActiveSession ? targetSessionId : nil), activeChatSessionId != expected {
            return rejectMacChatTurn(
                "The active chat changed before send. Your message was not sent."
            )
        }
        return nil
    }

    @MainActor
    private func started(_ task: Task<Void, Never>, card: (stream: AsyncStream<MacChatAdmissionReceipt>,
                         continuation: AsyncStream<MacChatAdmissionReceipt>.Continuation)?,
                         registered: NativeAgentShared.ScopedWaiter, accepted: MacChatTurnAcceptance) async -> MacChatStartedTurn {
        guard let card else {
            await registered.park()
            return .init(acceptance: accepted, task: task)
        }
        let outcome = Task {
            var pending = card.stream.makeAsyncIterator()
            return await pending.next()
        }
        return await withTaskCancellationHandler {
            let admitted: MacChatAdmissionReceipt = await outcome.value
                ?? (MacChatTurnAcceptance.rejected(message: "The card's turn stopped before admission."), nil)
            return .init(acceptance: admitted.acceptance, task: task, turnId: admitted.turn)
        } onCancel: { task.cancel() }
    }

    @MainActor
    private func arriveWhileWorking(
        _ text: String, attachments: [NativeAgentShared.MultimodalAttachment], hideUserBubble: Bool,
        arrival: TurnArrival, identity: MacChatTurnIdentity, turn: Turn,
        report: AsyncStream<MacChatAdmissionReceipt>.Continuation?
    ) async {
        defer { report?.finish() }
        let sid = identity.sessionId
        defer { TurnAdmission.releaseStop(turn) }
        if !hideUserBubble { showMacChatUserBubble(text, attachments: attachments, sessionId: sid, turn: turn) }
        while true {
            await awaitPendingCancelFlagWrite(for: sid)
            let admitted: TurnAdmission.Admitted<Bool>
            do {
                admitted = try await macChatTurns.runAdmittedTurn(sessionID: sid, arrival: arrival, turn: turn) { turn in
                    guard let generation = macChatTurns.reserveTurn(sessionId: sid) else { return false }
                    if let reason = await beginMacChatTurn(identity: identity, generation: generation, turn: turn, alreadyAccepted: report == nil) {
                        report?.yield((.rejected(message: reason), nil))
                        return true
                    }
                    do { try await MessageDelivery.take(turn, in: sid) }
                    catch {
                        await finishMacChatTurn(identity: identity, generation: generation)
                        throw error
                    }
                    await launchMacChatTurn(identity: identity, generation: generation, turn: turn, report: report) { [self] finish in
                        report?.yield((.accepted(sessionId: sid), identity.turnId))
                        await runMacChatTurnBody(text, attachments: attachments, sessionId: sid, generation: generation,
                                                 hideUserBubble: hideUserBubble, activityIdentity: identity, turn: turn)
                        await finish()
                    }.value
                    return true
                }
            } catch is CancellationError {
                await settleUnrunMacStop(identity, turn: turn)
                return
            } catch {
                if report != nil { retireUnrunMacArrival(identity) }
                presentMacChatTurn(.status(error.localizedDescription))
                report?.yield((.rejected(message: error.localizedDescription), nil))
                return
            }
            if case .steered(let into) = admitted { report?.yield((.accepted(sessionId: sid), into.turnID)) }
            guard case .ran(false) = admitted else { return }
            while macChatTurns.tasks[sid] != nil || macChatTurns.busySessions.contains(sid) {
                await macChatTurns.sessionSlotChange()
            }
        }
    }

    @MainActor
    private func beginMacChatTurn(identity: MacChatTurnIdentity, generation: Int, turn: Turn, alreadyAccepted: Bool = false) async -> String? {
        let lifecycle = await beginChatTurnLifecycle(identity: identity, generation: generation, at: Date())
        await awaitPendingCancelFlagWrite(for: identity.sessionId)
        if Task.isCancelled || macChatTurns.taskGenerations[identity.sessionId] != generation || ChatCancelFlag.isRaised(ChatCancelFlag.stop(on: turn)) {
            await settleUnrunMacStop(identity, turn: turn)
            if lifecycle.persisted { await finishMacChatTurn(identity: identity, generation: generation) }
            else { await abandonChatTurnLifecycleBeforeAdmission(identity: identity, generation: generation) }
            return "Chat admission was stopped"
        }
        if lifecycle.persisted, lifecycle.isCurrent { return nil }
        if !alreadyAccepted { retireUnrunMacArrival(identity) }
        await abandonChatTurnLifecycleBeforeAdmission(identity: identity, generation: generation)
        let message = "Chat could not start safely because its lifecycle receipt was not persisted"
        presentMacChatTurn(.status(message))
        return message
    }

    @MainActor
    func retireUnrunMacArrival(_ identity: MacChatTurnIdentity) {
        let root = macChatTurns.dataRoot
        do {
            guard let checkpoint = try TurnCheckpoint.read(dataRoot: root, sessionId: identity.sessionId, turnId: identity.turnId),
                  !ChatCancelFlag.interruptedForRestart(dataRoot: root, sessionId: identity.sessionId, runId: checkpoint.runId) else { return }
            try checkpoint.remove(dataRoot: root)
        } catch { ModuleLog.app("[chat] unrun send's checkpoint could not be removed: %@", error.localizedDescription) }
    }

    @MainActor
    private func settleUnrunMacStop(_ identity: MacChatTurnIdentity, turn: Turn) async {
        guard turn.rows.pinnedUserMessageID != nil else { retireUnrunMacArrival(identity); return }
        await settle { @MainActor [self] in
            await awaitPendingCancelFlagWrite(for: identity.sessionId)
            let stop = ChatCancelFlag.stop(on: turn)
            guard !ChatCancelFlag.interruptedForRestart(stop) else { return }
            _ = ChatCancelFlag.isRaised(stop)
            let stopReadFailure = ChatCancelFlag.readFailure(stop).map(TurnTraceRedactor.redactText)
            do {
                try await macChatClient.settleUnstartedChatStop(sessionId: identity.sessionId, turn: turn, stopReadFailure: stopReadFailure)
                _ = applyChatTurnLifecycleInput(.init(identity: identity, kind: .cancellationConfirmed(reason: stopReadFailure), occurredAt: Date()))
            } catch {
                presentMacChatTurn(.status("The stopped turn's final record could not be saved: \(error.localizedDescription)"))
            }
        }
    }

    @MainActor
    private func launchMacChatTurn(identity: MacChatTurnIdentity, generation: Int, turn: Turn,
        report: AsyncStream<MacChatAdmissionReceipt>.Continuation?,
        onSettled: @escaping @MainActor @Sendable () -> Void = {},
        run: @escaping @MainActor @Sendable (_ finish: @escaping @MainActor @Sendable () async -> Void) async -> Void
    ) -> Task<Void, Never> {
        let sid = identity.sessionId
        let finish: @MainActor @Sendable () async -> Void = { [self] in
            await finishMacChatTurn(identity: identity, generation: generation)
        }
        let task = Task { @MainActor in
            defer {
                report?.finish()
                onSettled()
            }
            if Task.isCancelled || macChatTurns.taskGenerations[sid] != generation || ChatCancelFlag.isRaised(ChatCancelFlag.stop(on: turn)) {
                await settleUnrunMacStop(identity, turn: turn)
            } else {
                _ = applyChatTurnLifecycleInput(MacChatTurnLifecycleInput(identity: identity, kind: .working(action: nil), occurredAt: Date()))
                await run(finish)
            }
            await finish()
        }
        if macChatTurns.taskGenerations[sid] == generation {
            macChatTurns.tasks[sid] = task
            macChatTurns.streamingSessions.insert(sid)
        }
        return task
    }

    @MainActor
    private func finishMacChatTurn(identity: MacChatTurnIdentity, generation: Int) async {
        if let closed = closeChatTurnLifecycleIntake(sessionId: identity.sessionId, turnId: identity.turnId, at: Date()) {
            await persistChatTurnLifecycleUpdate(identity: closed.identity)
        }
        _ = macChatTurns.finishRuntime(sessionId: identity.sessionId, generation: generation)
    }

    @MainActor
    func stopChatStream(sessionId: String? = nil,
                        runID: String? = nil,
                        revokeDriverControl: (@MainActor @Sendable () async -> Void)? = nil,
                        didWrite: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil) {
        let sid = sessionId ?? activeChatSessionId
        guard !sid.isEmpty else {
            didWrite?(.failure(NSError(domain: "NativeAgentChatSession", code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Stop requires a conversation id."])))
            return
        }
        if let turnId = macChatTurns.activeTurnIDsBySession[sid],
           let requested = requestChatTurnCancellation(
               sessionId: sid,
               turnId: turnId,
               at: Date()
           ) {
            Task { @MainActor in
                await persistChatTurnLifecycleUpdate(identity: requested.identity)
            }
        }
        macChatTurns.requestStop(sessionId: sid, runID: runID,
                                 revokeDriverControl: revokeDriverControl, didWrite: didWrite)
    }

    @MainActor
    func releaseControlForHandoff(sessionId: String,
                                  cancelRemoteTurn: @escaping @MainActor @Sendable () -> Void) async {
        macChatTurns.controlHandoffGenerations[sessionId, default: 0] += 1
        stopChatStream(sessionId: sessionId, revokeDriverControl: {
            await MacAttentionSessionStore.shared.revokeDriverControl()
            cancelRemoteTurn()
        })
        await awaitPendingCancelFlagWrite(for: sessionId)
    }

    @MainActor
    func awaitPendingCancelFlagWrite(for sessionId: String) async {
        while let pending = macChatTurns.pendingStopWrites[sessionId] {
            await pending.value
        }
    }
}
