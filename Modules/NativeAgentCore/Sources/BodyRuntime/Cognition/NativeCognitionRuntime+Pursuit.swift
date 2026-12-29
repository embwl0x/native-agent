import Foundation
@unsafe @preconcurrency import EventKit
import NativeAgentShared
import MacNerves
import MindCore
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+Pursuit.swift` | Observe Desk work and compare the previous and current readiness of parked steps |

extension NativeCognitionRuntime {
    private func currentPursuitIntent(_ state: DeskState?, now: Date) -> (activeTask: String, goal: String)? {
        guard !isAdmissionClosed, pursuitReadRevision == DeskStore.currentRevision, let state,
              let piece = WorkInHand.read(state, dataRoot: dataRoot, at: now), piece.standing == .going,
              let p = state.items.first(where: { $0.handle == piece.handle })?.pursuit else { return nil }
        func bound(_ s: String) -> String { String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) }
        return (activeTask: bound(p.why), goal: bound(p.aim.met))
    }

    func startPursuitObservationIfNeeded() async {
        guard !isAdmissionClosed, pursuitObservationTask == nil else { return }
        startCognitiveSourceObservations()
        let sourceObservations = sourceWakes
        let deskEvents = EventDeadlinePhysiology.storeAndFileEvents(paths: [
            dataRoot.appendingPathComponent("desk/desk_ops.jsonl"),
            DeskStore(dataRoot: dataRoot).basePath,
            DeskStore(dataRoot: dataRoot).archivePath
        ])
        let events = EventDeadlinePhysiology.storeAndFileEvents(paths: [
            dataRoot.appendingPathComponent("workflows/approvals/requests.json")
        ])
        let sources = EventDeadlinePhysiology.storeAndFileEvents(paths: [
            dataRoot.appendingPathComponent("security/mac_integration_permissions.json")
        ], notifications: [
            .EKEventStoreChanged, .NSSystemTimeZoneDidChange, MacIntegrationPermissionStore.DidChange.name,
            MacIntegrationFacade.SystemStatusesDidChange.name
        ])
        let ownChanges = NotificationCenter.default.invalidations(for: OwnWork.Changed.self)
        let trustChanges = EventDeadlinePhysiology.storeAndFileEvents(paths: [TrustCenter.policyURL(dataRoot: dataRoot)])
        let root = dataRoot
        pursuitObservationTask = Task { [weak self] in
            await withTaskCancellationHandler {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { [weak self] in
                        for await _ in deskEvents {
                            guard !Task.isCancelled else { return }
                            await self?.pursuitSourceInvalidated()
                            await self?.reofferQueueMoments()
                        }
                    }
                    group.addTask { [weak self] in
                        for await _ in events {
                            guard !Task.isCancelled else { return }
                            await self?.pursuitSourceInvalidated()
                        }
                    }
                    group.addTask { [weak self] in
                        for await _ in ownChanges {
                            guard !Task.isCancelled else { return }
                            await self?.pursuitSourceInvalidated()
                            await self?.reofferQueueMoments()
                            await self?.senseHour()
                        }
                    }
                    group.addTask { [weak self] in
                        for await _ in sources {
                            guard !Task.isCancelled else { return }
                            await self?.sourceTimesChanged()
                        }
                    }
                    group.addTask { [weak self] in
                        for await _ in trustChanges {
                            guard !Task.isCancelled else { return }
                            if await UnattendedWork.allowed(dataRoot: root) { await self?.reofferQueueMoments() }
                            await self?.sourceTimesChanged(force: true)
                        }
                    }
                }
            } onCancel: {
                sourceObservations.cancelObservations()
            }
        }
        carriedExperienceObservationTask = Task { [weak self, root = dataRoot] in
            let store = ExperienceStore.at(root)
            let changes = await store.changes(of: { !$0.owes.isEmpty }), rows = await store.rows()
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in
                    let reminders = await store.changes { Self.owesReminder($0) && $0.owes[Door.conversation("").key]?.phase == .owed }
                    for await _ in reminders {
                        guard !Task.isCancelled else { return }
                        await self?.deliverReminderCopies()
                    }
                }
                group.addTask { [weak self] in
                    for await _ in changes {
                        guard !Task.isCancelled else { return }
                        await self?.carriedConditionsChanged()
                        await self?.reviewEndings()
                    }
                }
                group.addTask { [weak self] in
                    for await row in rows {
                        guard !Task.isCancelled else { return }
                        await self?.committed(row)
                    }
                }
            }
        }
        turnIdleObservationTask = Task { [weak self, root = dataRoot] in
            for await _ in ChatTurnSteering.turnEnds(dataRoot: root) {
                guard !Task.isCancelled else { return }
                await self?.startPursuitRefresh()
                await self?.deliverReminderCopies()
                guard !ChatTurnSteering.hasOpenResidentTurn(dataRoot: root) else { continue }
                await AdaptiveMemoryPromoter.shared.drainOwedMomentsAtWake()
                guard !Task.isCancelled, !ChatTurnSteering.hasOpenResidentTurn(dataRoot: root) else { continue }
                await ExperienceStore.at(root).maintainIfDue()
            }
        }
        meetingsTask = Task(priority: .utility) { [root = dataRoot] in
            for await _ in ChatTurnSteering.turnEnds(dataRoot: root) {
                guard !Task.isCancelled else { return }
                await Met.keep(dataRoot: root) { !ChatTurnSteering.hasOpenResidentTurn(dataRoot: root) }
            }
        }
        await OneClock.at(dataRoot).observeQueue { [weak self] in
            await self?.startPursuitRefresh()
        }
    }

    private func carriedConditionsChanged() async {
        guard pursuitCandidates.contains(where: { !$0.status.isTerminal && $0.blockedOn.contains { $0.hasPrefix("exp:") } }) else { return }
        guard !carriedReleaseRunning else { carriedReleaseAgain = true; return }
        carriedReleaseRunning = true
        defer { carriedReleaseRunning = false }
        repeat {
            carriedReleaseAgain = false
            guard !isFlushedForTermination else { return }
            do { try await MyQueueReady.release(items: DeskStore(dataRoot: dataRoot).liveState().items, dataRoot: dataRoot) }
            catch { ModuleLog(category: "Cognition")("Wait conditions unavailable: %@", error.localizedDescription) }
        } while carriedReleaseAgain
    }

    func sourceTimesChanged(force: Bool = false) async {
        sourceWakes.sourceTimesDirty = true
        guard force || pursuitRefreshInFlight || pursuitCandidates.contains(where: {
            MyQueue.carries($0) && ($0.step?.pendingSources.isEmpty == false
                || $0.step?.needs.flatMap(DeskRoom.Declaration.init)?.hasTime == true)
        }) else { return }
        await pursuitSourceInvalidated()
    }

    func sourceTimeReady(_ item: DeskItem) async -> Bool {
        guard let source = item.step?.following, !source.released, source.lost == nil else { return true }
        do {
            if try await QueueSourceTime.reconcile([item], releasing: true, dataRoot: dataRoot) {
                await pursuitSourceInvalidated()
            }
        } catch {
            queueFailed("time", item.handle, error.localizedDescription)
        }
        return false
    }

    private func pursuitSourceInvalidated() async {
        guard !isAdmissionClosed else { return }
        pursuitRead.write {
            pursuitReadRevision = nil
            attentionProjection.replacePursuit(activeTask: nil, goal: nil)
        }
        if pursuitRefreshInFlight {
            pursuitRefreshQueued = true
            return
        }
        await startPursuitRefresh()
    }

    func startPursuitRefresh() async {
        guard !isAdmissionClosed else { return }
        if pursuitRefreshInFlight {
            pursuitRefreshQueued = true
            return
        }
        pursuitRefreshInFlight = true
        pursuitRefreshTask = Task { [weak self] in
            await self?.finishPursuitRefresh()
        }
    }

    public func carriedPresenceChanged() async {
        await startPursuitRefresh()
    }

    public func carriedSignal(_ signal: String, payload: [String: JSONValue], watchOnly: Bool = false, readsOnly: Bool = false) async {
        guard !isAdmissionClosed, !Task.isCancelled,
              !signal.hasPrefix("schedule:"), !["held", "resumed"].contains(signal) else { return }
        let peers = PartWakeCoordinator.signalPeers(payload)
        let summary = !peers.isEmpty || signal.hasPrefix("file.changed:")
            ? "" : (payload["path"]?.stringValue).map { String($0.prefix(160)) } ?? ""
        await releaseSignal(signal, summary: summary, peers: peers, watchOnly: watchOnly, readsOnly: readsOnly)
    }

    func releaseSignal(_ signal: String, summary: String = "", peers: [String], watchOnly: Bool = true, readsOnly: Bool = false,
                       elevated: [String] = [], access: ICloudChatFileAccessPolicy.Ceiling? = nil) async {
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        do {
            let root = dataRoot
            if try await MyQueue.releaseSignal(signal, summary: summary, peers: peers, watchOnly: watchOnly, readsOnly: readsOnly,
                elevated: elevated, access: access, canReleaseTainted: { $0.say == nil && ($0.action == nil || PartWakeCoordinator.habitReadsOnly($0, dataRoot: root)) },
                store: DeskStore(dataRoot: root), at: now()) {
                await startPursuitRefresh()
            }
        } catch {
            ModuleLog(category: "Cognition")("Body signal intention release unavailable: %@", error.localizedDescription)
        }
    }

    static func declaration(_ entry: MyQueue.Entry) -> String? {
        entry.step.causalWait.map { MyQueue.causalPrefix(entry.item.handle, $0) }
    }

    private func finishPursuitRefresh() async {
        var changes: PursuitChanges?
        let snapshot = await pursuitRead.read({ await readPursuits() }, publish: { changes = publishPursuits($0) })
        if let changes { await deliverPursuitChanges(changes, snapshot: snapshot) }

        pursuitRefreshInFlight = false
        pursuitRefreshTask = nil
        if let failure = snapshot.failure {
            OrganJudge.beat("pursuit_refresh", .failed, note: failure)
        } else if let state = snapshot.state {
            let carried = state.items.filter { Self.carries($0) && !$0.status.isTerminal }.count
            OrganJudge.beat("pursuit_refresh", carried > 0 ? .worked : .nothing, note: "\(carried) carried steps open on the Desk",
                yield: carried)
        }
        guard !isAdmissionClosed else { pursuitRefreshQueued = false; return }
        let intent = currentPursuitIntent(snapshot.state, now: now())
        attentionProjection.replacePursuit(
            activeTask: intent?.activeTask,
            goal: intent?.goal
        )
        let needsFollowUp = pursuitRefreshQueued
        pursuitRefreshQueued = false
        if needsFollowUp {
            await startPursuitRefresh()
        } else if carriedSayTask == nil {
            carriedSayTask = Task { [weak self] in await self?.considerMoments() }
        }
    }

    private typealias PursuitSnapshot = (state: DeskState?, revision: UInt64, context: MyQueue.Context?, failure: String?)

    private struct PursuitChanges {
        var signals: [(String, SomaticSignalKind)] = []
        var changedDeskTargets: Set<String> = []
        var watchedItems: [DeskItem] = []
        var readied: [MyQueue.Entry] = []
        var sourceItems: [DeskItem] = []
        var room: [MyQueue.Entry] = []
    }

    private func readPursuits() async -> PursuitSnapshot {
        let root = dataRoot, clock = now
        let task = Task.detached(priority: .utility) {
            let revision = DeskStore.currentRevision
            let state: DeskState?, readFailure: String?
            do { state = try await DeskStore(dataRoot: root).liveState(); readFailure = nil }
            catch is CancellationError { state = nil; readFailure = nil }
            catch { state = nil; readFailure = "the Desk could not be read: " + error.localizedDescription }
            let context: MyQueue.Context?, conditionsFailure: String?
            do {
                if let state {
                    context = try await AgentScreen.queueContext(items: state.items, dataRoot: root, now: clock())
                } else { context = nil }
                conditionsFailure = nil
            } catch is CancellationError {
                context = nil; conditionsFailure = nil
            } catch {
                context = nil
                conditionsFailure = "queue conditions are unavailable: " + error.localizedDescription
            }
            return (state: state, revision: revision, context: context, failure: readFailure ?? conditionsFailure)
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func publishPursuits(_ snapshot: PursuitSnapshot) -> PursuitChanges? {
        pursuitReadRevision = nil
        guard !isAdmissionClosed, snapshot.revision == DeskStore.currentRevision,
              let state = snapshot.state else { return nil }
        var changes = PursuitChanges()
        let before = Dictionary(pursuitCandidates.map { ($0.handle, $0) }, uniquingKeysWith: { first, _ in first })
        changes.sourceItems = state.items.filter { item in
            guard MyQueue.carries(item), let step = item.step, !step.pendingSources.isEmpty else { return false }
            return sourceWakes.sourceTimesDirty || before[item.handle]?.step?.pendingSources != step.pendingSources
        }
        let open = DeskRoom.open(state.items, at: now())
        if !open.isEmpty {
            let earlier = DeskRoom.open(pursuitCandidates, at: pursuitCarriedContext?.now ?? now())
            let pending = open.filter { $0.step.room?.loss != nil }
            lazy var wasReady = MyQueueReady.Index(pursuitCandidates, now: pursuitCarriedContext?.now ?? now())
            lazy var ready = MyQueueReady.Index(state.items, now: now())
            if sourceWakes.sourceTimesDirty || QueueSourceTime.scope(open) != QueueSourceTime.scope(earlier)
                || pending.contains(where: { entry in
                    guard let prior = before[entry.item.handle] else { return true }
                    return prior.step?.room != entry.step.room || !wasReady.isReady(prior) && ready.isReady(entry.item)
                }) {
                changes.room = open
            }
        }
        sourceWakes.sourceTimesDirty = false
        let instant = snapshot.context?.now ?? now()
        let targets = Set(state.items.flatMap { MyQueue.deskWatchTargets($0, at: instant) })
        if !targets.isEmpty {
            changes.watchedItems = state.items.filter { item in
                guard targets.contains(item.handle), let old = before[item.handle] else { return false }
                return item.changedForWatch(since: old)
            }
        }
        let watched = Set(state.items.compactMap(MyQueue.causalEntry).flatMap { $0.step.causalWait?.trigger.targets ?? [] })
        if !watched.isEmpty {
            let live = Dictionary(state.items.filter { watched.contains($0.handle) }.map { ($0.handle, $0.updatedAt) },
                uniquingKeysWith: { first, _ in first })
            changes.changedDeskTargets = Set(watched.filter { before.isEmpty || before[$0]?.updatedAt != live[$0] })
        }
        let declared = state.items.compactMap(MyQueue.causalEntry)
        causalReplays.formIntersection(declared.compactMap(Self.declaration))
        let parked = declared.filter { before[$0.item.handle] != nil || $0.step.causalWait?.trigger.needsReview == true }
        if !parked.isEmpty {
            let was = DeskSequencing.compute(items: pursuitCandidates, now: pursuitCarriedContext?.now ?? now())
            let plan = DeskSequencing.compute(state, now: snapshot.context?.now ?? now())
            changes.readied = parked.filter { entry in
                guard plan.byHandle[entry.item.handle]?.isReady == true, let declaration = Self.declaration(entry) else { return false }
                if entry.step.causalWait?.trigger.needsReview == true, before[entry.item.handle]?.updatedAt != entry.item.updatedAt { return true }
                return was.byHandle[entry.item.handle]?.isReady != true || causalReplays.contains(declaration)
            }
        }
        let baselined = pursuitBaselined
        pursuitBaselined = true
        pursuitCandidates = state.items
        pursuitCarriedContext = snapshot.context
        pursuitQueue = nil
        pursuitReadRevision = snapshot.revision
        for item in state.items {
            let wasCarried = before[item.handle].map { !$0.status.isTerminal && Self.carries($0) } == true
            guard Self.carries(item) || wasCarried else { continue }
            if item.status.isTerminal || !Self.carries(item) {
                if wasCarried && item.status.isTerminal {
                    changes.signals.append((item.handle, item.status == .canceled ? .deskItemCancelled : .deskItemClosed))
                }
            } else if !wasCarried {
                if baselined { changes.signals.append((item.handle, .deskItemCreated)) }
            } else if item.status == .blocked, before[item.handle]?.status != .blocked {
                changes.signals.append((item.handle, .deskItemBlocked))
            }
        }
        return changes
    }

    private func deliverPursuitChanges(_ changes: PursuitChanges, snapshot: PursuitSnapshot) async {
        let root = dataRoot
        if !changes.sourceItems.isEmpty {
            do {
                if try await QueueSourceTime.reconcile(changes.sourceItems, dataRoot: root) { await sourceTimesChanged() }
            } catch {
                sourceWakes.sourceTimesDirty = true
                queueFailed("time", MyQueueReady.owner, error.localizedDescription)
            }
        }
        if !changes.room.isEmpty {
            await releaseRoomLosses(changes.room, revision: snapshot.revision)
        }
        for item in changes.watchedItems {
            let step = item.step
            await releaseSignal("desk.changed:" + item.handle, peers: step?.peers ?? [], elevated: step?.elevated ?? [],
                                access: step?.fileAccessCeiling)
        }
        let queueDate = now()
        let index = MyQueueReady.Index(pursuitCandidates, now: queueDate)
        await fileDueReminders(index, at: queueDate, revision: snapshot.revision)
        if let state = snapshot.state { await BodyAwake.shared.keep(state, dataRoot: root) }
        await carriedConditionsChanged()
        let readied = changes.readied
        if !readied.isEmpty {
            let declarations = Set(readied.compactMap(Self.declaration))
            rowsLookedFor.subtract(declarations)
            do {
                try await releaseCommittedCauses(of: readied)
                causalReplays.subtract(declarations)
            } catch {
                causalReplays.formUnion(declarations)
                if !(error is CancellationError) {
                    queueFailed("replay", MyQueueReady.owner, "What a ready item waited for could not be looked up: " + error.localizedDescription
                        + ". The next Desk refresh looks it up again.")
                }
            }
            await releaseCausalMoments(.review, only: declarations)
            let targets = Set(readied.flatMap { $0.step.causalWait?.trigger.targets ?? [] })
            if !targets.isEmpty { await releaseCausalMoments(.desk(changed: targets), only: declarations) }
            await reofferQueueMoments()
        }
        if !changes.changedDeskTargets.isEmpty { await releaseCausalMoments(.desk(changed: changes.changedDeskTargets)) }
        await releaseCausalMoments(.time)
        if pursuitReadRevision == snapshot.revision, !isAdmissionClosed, !Task.isCancelled {
            pursuitQueue = await queuePass(index, at: queueDate, context: snapshot.context, revision: snapshot.revision)
        }
        await releaseRowsAlreadyCommitted()
        for (handle, kind) in changes.signals {
            await ingestOrganismSignal(kind: kind, sourceOrgan: "carry." + handle,
                metadata: ["predictionCorrelationId": .string(handle)],
                persistSynchronously: false)
        }
        if !isAdmissionClosed {
            await rescheduleResidualRepairDeadline()
        }
    }

    static func carries(_ item: DeskItem) -> Bool {
        MyQueue.carries(item)
    }

    static func deskDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = NativeTimestampFormat.parseISO8601FractionalFirst(trimmed) { return date }
        let day = DateFormatter()
        day.calendar = Calendar(identifier: .gregorian)
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = .current
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: trimmed)
    }
}
