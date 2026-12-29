import Foundation
import NativeAgentCore
import NativeAgentShared
import Observation
import PersistenceCore
import SenseCore
// Blueprint: | `TurnFaceProjection.swift` | `TurnFaceProjection`: off-main finished turn faces, ordered from canonical owners, one movement deadline per eligible turn and the lifecycle changes folded into its record |

actor TurnFaceProjection {
    struct Input: Sendable {
        let knownSessions: [ChatSession]
        let lifecycles: [String: MacChatTurnLifecycleState]
        let busy: Set<String>
        let streaming: Set<String>
        let replying: Set<String>
        let active: [String: String]
        let previews: [String: TurnFace.Preview]
        let nowOn: [String: String]
        let name: String
    }

    private struct Reading: Equatable {
        struct Flight: Equatable {
            let run: String
            let turn: String
            let acceptedAt: Date
            let line: String?
        }
        let state: MacChatTurnLifecycleState?
        let busy: Bool
        let streaming: Bool
        let replying: Bool
        let active: String?
        let preview: TurnFace.Preview?
        let nowOn: String?
        let flights: [Flight]
    }
    private struct Shared: Equatable {
        let approvals: ApprovalsFacade.Snapshot
        let name: String
    }

    private let source: FaceFeedSource
    private let pages: PartFaces
    let dataRoot: URL
    private let approvals: ApprovalsFacade
    private let bodyField: BodyField?
    private var sent: [String: TurnFace] = [:]
    private var notices: [String: StoreReloadDebouncer.Timer] = [:]
    private var readings: [String: Reading] = [:]
    private var shared: Shared?
    private var sentSessions: TurnSessionsFace?
    var records: [String: TurnRecord] = [:]
    var recordOrder: [String] = []
    var recordedTurn: [String: String] = [:]
    var settlements: NotificationCenter.ObservationToken?

    init(source: FaceFeedSource, pages: PartFaces, dataRoot: URL, approvals: ApprovalsFacade, bodyField: BodyField?) {
        self.bodyField = bodyField
        self.source = source
        self.pages = pages
        self.dataRoot = dataRoot
        self.approvals = approvals
    }

    isolated deinit {
        for session in Array(notices.keys) { notices[session]?.cancel() }
        if let settlements { NotificationCenter.default.removeObserver(settlements) }
    }

    func sessionsFace() -> TurnSessionsFace? { sentSessions }

    func post(_ input: Input) async {
        let approvalSnapshot = await approvals.snapshot()
        let flight = ChatCancelFlag.inFlightTurns(dataRoot: dataRoot)
        let flightsBySession = Dictionary(grouping: flight, by: \.sessionId)
        let known = Dictionary(input.knownSessions.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sessions = Set(input.lifecycles.keys).union(known.keys).union(input.busy).union(input.streaming)
            .union(input.replying).union(input.active.keys).union(input.previews.keys).union(flightsBySession.keys)
        var streaming: Set<String> = [], working: Set<String> = []
        var placesChanged = false
        let together = Shared(approvals: approvalSnapshot, name: input.name)
        let sharedMoved = shared != together
        shared = together
        for session in sessions.union(sent.keys).sorted() {
            let state = input.lifecycles[session]
            let flights = (flightsBySession[session] ?? []).map {
                Reading.Flight(run: $0.runId, turn: $0.turnId, acceptedAt: $0.acceptedAt, line: $0.modelCall?.model)
            }.sorted { ($0.acceptedAt, $0.run) < ($1.acceptedAt, $1.run) }
            if input.streaming.contains(session), state?.replyTextSettled != true { streaming.insert(session) }
            if input.busy.contains(session), state?.replyTextSettled != true { working.insert(session) }
            let reading = Reading(state: state, busy: input.busy.contains(session), streaming: input.streaming.contains(session),
                replying: input.replying.contains(session), active: input.active[session], preview: input.previews[session],
                nowOn: input.nowOn[session], flights: flights)
            guard sharedMoved || readings[session] != reading || !sessions.contains(session) else { continue }
            readings[session] = reading
            let turn = state?.presentation
            let presentedID = input.active[session] ?? (turn?.isTerminal == false ? state?.identity.turnId : nil)
            let answering = flights.last { (presentedID == nil || presentedID == $0.turn) && $0.line != nil }?.line
            let settled = state?.replyTextSettled == true
            let busy = input.busy.contains(session) && !settled
            let streams = input.streaming.contains(session) && !settled
            var steps: [TurnFace.Step] = []
            for activity in turn?.activities ?? [] where !activity.phase.isTerminal {
                guard let state, let detail = activity.detail ?? activity.title else { continue }
                let outcome: TurnFace.Step.Outcome?
                switch activity.outcome {
                case .ok: outcome = .ok
                case .refused: outcome = .refused
                case .failed: outcome = .failed
                case nil: outcome = nil
                }
                let digest = activity.unstartedID.map { SHA256Hex.of(utf8: $0) }
                let id = state.identity.turnId + "#" + String(activity.id) + (digest.map { "#" + $0 } ?? "")
                steps.append(.init(id: id, text: detail, outcome: outcome,
                                   isRunning: activity.runningCall != nil && !state.presentation.isTerminal, startedAt: activity.occurredAt,
                                   disposition: activity.disposition, title: activity.title, link: activity.link, invocation: activity.callID))
            }
            let doing = turn?.runningStep.flatMap { $0.title ?? $0.detail }
            let writing = doing == nil && turn?.isTerminal == false ? turn?.writing : nil
            let current = turn.flatMap { $0.isTerminal ? nil : doing ?? writing?.detail ?? $0.currentAction }
            let liveLine = turn.map { $0.currentAction ?? $0.words }
            let preview = input.previews[session]
            let waiting = turn?.phase == .waiting || turn?.phase == .retrying
            let what = waiting && doing == nil ? turn?.currentAction
                : preview?.imageError ?? (preview?.isShowable == true ? preview?.caption : doing ?? turn?.currentAction)
            let approval = state.flatMap {
                TurnCardReadout.approval(for: $0, approvals: approvalSnapshot.records, parseTimestamp: NativeTimestampFormat.parseISO8601FractionalFirst)
            }
            var value = TurnFace(
                sessionID: session, turnID: state?.identity.turnId, activeTurnID: input.active[session],
                phase: state.map { TurnCardReadout.phase(of: $0, approval: approval) },
                isInFlight: !flights.isEmpty,
                card: TurnCardReadout.card(for: state, sessionId: session, personaName: input.name, approval: approval),
                isBusy: busy, isStreaming: streams, isReplying: input.replying.contains(session) && !settled,
                isThinking: (busy || streams) && turn.map { !$0.isTerminal && !$0.isWriting } != false,
                liveLine: current ?? liveLine,
                workPill: what.map { "Working · " + TodayWords.bounded($0, limit: 36) },
                steps: Array(steps.reversed()), preview: preview, approvalStatus: approvalSnapshot.status,
                nowOn: state.map { !$0.presentation.isTerminal } == true ? input.nowOn[session] : nil,
                answering: answering, isReplySettled: settled
            )
            let previous = sent[session]
            if previous?.turnID != value.turnID { cancelNotice(session) }
            setNotice(&value)
            if previous?.nowOn != value.nowOn { placesChanged = true }
            if previous != value {
                sent[session] = value
                await source.post(value, at: .turn(session: session))
                let run = flights.first { $0.turn == value.turnID }?.run
                await postSteps(value, after: previous, run: run)
                note(value, doing: writing?.line ?? value.liveLine, clock: turn.map { TurnRecord.Clock(startedAt: $0.startedAt, endedAt: $0.endedAt, ended: $0.isTerminal) },
                     at: Date())
            }
            if !sessions.contains(session) {
                sent[session] = nil
                readings[session] = nil
                settleRecord(of: session, at: Date())
            }
        }
        if placesChanged { await bodyField?.places(sent.compactMapValues(\.nowOn), dataRoot: dataRoot) }
        var roster = TurnSessionsFace(activeTurnIDs: input.active,
            inFlightTurnIDs: Set(flight.map(\.turnId)), streamingSessionIDs: streaming)
        roster.busySessionIDs = working
        roster.movements = input.lifecycles.keys.sorted().compactMap { session in
            guard let state = input.lifecycles[session], !state.presentation.isTerminal else { return nil }
            let runID = flightsBySession[session]?.first { $0.turnId == state.identity.turnId }?.runId
            return TurnCardReadout.movement(for: state, runID: runID,
                title: known[session]?.displayTitle.trimmedNonEmpty)
        }
        if sentSessions != roster {
            await source.post(roster, at: .turns)
            sentSessions = roster
            NotificationCenter.default.post(TurnSessionsFace.Published())
        }
    }

    private func setNotice(_ face: inout TurnFace) {
        let session = face.sessionID
        guard let state = readings[session]?.state, let card = face.card, face.isRunning, !face.isReplySettled,
              !card.isTerminal, !card.cancellationPending, card.approval?.outcome != .pending, face.phase != .waiting,
              face.phase == .stalled || (card.clock.stepStartedAt == nil && !face.steps.contains(where: \.isRunning)) else {
            cancelNotice(session)
            return
        }
        let since = state.presentation.lastMovementAt
        let delay = since.addingTimeInterval(TurnFace.movementNoticeAfter).timeIntervalSinceNow
        if face.phase == .stalled || delay <= 0 {
            cancelNotice(session)
            face.showStill(since: since)
        } else if notices[session] == nil {
            notices[session, default: .init()].schedule(delay: .seconds(delay)) { [weak self] expected in
                await self?.checkMovement(session, expected: expected)
            }
        }
    }

    private func cancelNotice(_ session: String) {
        notices[session]?.cancel()
        notices[session] = nil
    }

    private func checkMovement(_ session: String, expected: UInt64) async {
        guard !Task.isCancelled, notices[session]?.take(expected) == true, var value = sent[session] else { return }
        notices[session] = nil
        setNotice(&value)
        guard value.card?.clock.stillSince != nil else { return }
        sent[session] = value
        await source.post(value, at: .turn(session: session))
    }

    private func postSteps(_ turn: TurnFace, after previous: TurnFace?, run: String?) async {
        let subject = Self.liveStepSubject(turn)
        let prior = previous.flatMap(Self.liveStepSubject)
        let page = PageFaceKey.turnSteps(turn.sessionID)
        if prior != nil, prior != subject {
            await settle { [pages] in await pages.retireTransient(page: page) }
        }
        guard let subject, subject != prior || turn.steps != previous?.steps else { return }
        var actions: [PartFace.Action] = []
        if let run {
            let args: [String: PartFace.Value] = ["session": .string(turn.sessionID), "turn": .string(subject), "run": .string(run)]
            if await ChatTurnSteering.shared.canWithdrawUnstarted(in: .init(sessionId: turn.sessionID, turnId: subject),
                                                                 run: run, dataRoot: dataRoot) {
                let withdraw = ChatTurnSteering.OwnerAct.withdrawUnstarted.rawValue
                actions.append(.init(id: withdraw, label: "Withdraw unstarted steps", role: .primary, doors: ["mac"], call: .init(withdraw, args)))
            }
            let stop = ChatTurnSteering.OwnerAct.stop.rawValue
            actions.append(.init(id: stop, label: "Stop", doors: ["mac"], call: .init(stop, args)))
        }
        await pages.publishTransient(page: page, subject: subject,
            face: .turnSteps(Array(turn.steps.prefix(3).reversed())),
            levers: actions.isEmpty ? [] : [.init(id: "turn-controls", style: .note,
                rows: [.init(id: subject, title: "Remaining work", actions: actions)])])
    }

    private static func liveStepSubject(_ turn: TurnFace) -> String? {
        guard let id = turn.turnID, turn.activeTurnID == id, turn.phase?.isTerminal == false, !turn.steps.isEmpty else { return nil }
        return id
    }
}

extension TurnsFacade {
    func bindTurnFaces(source: FaceFeedSource, pages: PartFaces, approvals: ApprovalsFacade, persona: PersonaFacade, transcripts: TranscriptsFacade) {
        turnFaceProjection = TurnFaceProjection(source: source, pages: pages, dataRoot: dataRoot, approvals: approvals, bodyField: bodyField)
        transcripts.bindSessionFaces()
        transcripts.sessionIndexDidPublish = { [weak self, weak persona, weak transcripts] in
            guard let self, let persona, let transcripts else { return }
            self.publishTurnFaces(persona: persona, transcripts: transcripts)
        }
        runtime.faceDidChange = { [weak self, weak persona, weak transcripts] in
            guard let self, let persona, let transcripts else { return }
            publishTurnFaces(persona: persona, transcripts: transcripts)
            transcripts.publishSessionFaces()
        }
        turnFlightObserver = NotificationCenter.default.observeSynchronously(
            for: ChatCancelFlag.InFlightDidChange.self
        ) { [weak self, weak persona, weak transcripts] in
            Task { @MainActor in
                guard let self, let persona, let transcripts else { return }
                self.publishTurnFaces(persona: persona, transcripts: transcripts)
                transcripts.publishSessionFaces()
            }
        }
        let publish: @MainActor @Sendable () -> Void = { [weak self, weak persona, weak transcripts] in
            guard let self, let persona, let transcripts else { return }
            self.publishTurnFaces(persona: persona, transcripts: transcripts)
        }
        let profiles = Observations { _ = (persona.profile, persona.profileError) }
        approvalFaceChanges?.cancel()
        approvalFaceChanges = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await _ in await approvals.changes() {
                        guard !Task.isCancelled else { return }
                        await publish()
                    }
                }
                for await _ in profiles {
                    guard !Task.isCancelled else { break }
                    publish()
                }
                group.cancelAll()
            }
        }
        publish()
    }

    private func publishTurnFaces(persona: PersonaFacade, transcripts: TranscriptsFacade) {
        guard let projection = turnFaceProjection else { return }
        let input = TurnFaceProjection.Input(
            knownSessions: transcripts.sessions,
            lifecycles: runtime.lifecycleBySession, busy: runtime.busySessions, streaming: runtime.streamingSessions,
            replying: runtime.replyingSessions, active: runtime.activeTurnIDsBySession, previews: runtime.screenPreviewBySession,
            nowOn: runtime.nowOnBySession, name: persona.displayName
        )
        pendingTurnFaceInput = input
        guard turnFacePublication == nil else { return }
        turnFacePublication = Task.detached { [weak self] in
            while let input = await self?.takeTurnFaceInput() { await projection.post(input) }
        }
    }

    private func takeTurnFaceInput() -> TurnFaceProjection.Input? {
        defer { pendingTurnFaceInput = nil }
        if pendingTurnFaceInput == nil { turnFacePublication = nil }
        return pendingTurnFaceInput
    }
}
