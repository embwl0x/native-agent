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
            MyQueue.carries($0) && $0.step?.following?.released == false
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

    public func carriedSignal(_ signal: String, payload: [String: JSONValue], watchOnly: Bool = false) async {
        guard !isAdmissionClosed, !Task.isCancelled,
              !signal.hasPrefix("schedule:"), !["held", "resumed"].contains(signal) else { return }
        do {
            let peers = PartWakeCoordinator.signalPeers(payload)
            let summary = !peers.isEmpty || signal.hasPrefix("file.changed:")
                ? "" : (payload["path"]?.stringValue).map { String($0.prefix(160)) } ?? ""
            let root = dataRoot
            if try await MyQueue.releaseSignal(signal, summary: summary, peers: peers, watchOnly: watchOnly,
                canReleaseTainted: { $0.say == nil && ($0.action == nil || PartWakeCoordinator.habitReadsOnly($0, dataRoot: root)) },
                store: DeskStore(dataRoot: root), at: now()) {
                await startPursuitRefresh()
            }
        } catch {
            ModuleLog(category: "Cognition")("Body signal intention release unavailable: %@", error.localizedDescription)
        }
    }

    private static func declaration(_ entry: MyQueue.Entry) -> String? {
        entry.step.causalWait.map { MyQueue.causalPrefix(entry.item.handle, $0) }
    }

    private func finishPursuitRefresh() async {
        let root = dataRoot, clock = now
        var published = false
        var signals: [(String, SomaticSignalKind)] = []
        var changedDeskTargets: Set<String> = []
        var readied: [MyQueue.Entry] = []
        var sourceItems: [DeskItem] = []
        let snapshot = await pursuitRead.read({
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
        }, publish: { snapshot in
            pursuitReadRevision = nil
            guard !isAdmissionClosed, snapshot.revision == DeskStore.currentRevision,
                  let state = snapshot.state else { return }
            let before = Dictionary(pursuitCandidates.map { ($0.handle, $0) }, uniquingKeysWith: { first, _ in first })
            sourceItems = state.items.filter { item in
                guard MyQueue.carries(item), let source = item.step?.following, !source.released, source.lost == nil else { return false }
                return sourceWakes.sourceTimesDirty || before[item.handle]?.step?.following != source
            }
            sourceWakes.sourceTimesDirty = false
            let watched = Set(state.items.compactMap { item -> String? in
                guard let entry = MyQueue.causalEntry(item), case .desk(let handle)? = entry.step.causalWait?.trigger else { return nil }
                return handle
            })
            if !watched.isEmpty {
                let live = Dictionary(state.items.filter { watched.contains($0.handle) }.map { ($0.handle, $0.updatedAt) },
                    uniquingKeysWith: { first, _ in first })
                changedDeskTargets = Set(watched.filter { before.isEmpty || before[$0]?.updatedAt != live[$0] })
            }
            let declared = state.items.compactMap(MyQueue.causalEntry)
            causalReplays.formIntersection(declared.compactMap(Self.declaration))
            let parked: [MyQueue.Entry] = before.isEmpty ? [] : declared.filter { before[$0.item.handle] != nil }
            if !parked.isEmpty {
                let was = DeskSequencing.compute(items: pursuitCandidates, now: pursuitCarriedContext?.now ?? now())
                let plan = DeskSequencing.compute(state, now: snapshot.context?.now ?? now())
                readied = parked.filter { entry in
                    guard plan.byHandle[entry.item.handle]?.isReady == true, let declaration = Self.declaration(entry) else { return false }
                    return was.byHandle[entry.item.handle]?.isReady != true || causalReplays.contains(declaration)
                }
            }
            let baselined = pursuitBaselined
            pursuitBaselined = true
            pursuitCandidates = state.items
            pursuitCarriedContext = snapshot.context
            pursuitQueue = nil
            pursuitReadRevision = snapshot.revision
            published = true
            for item in state.items {
                let wasCarried = before[item.handle].map { !$0.status.isTerminal && Self.carries($0) } == true
                guard Self.carries(item) || wasCarried else { continue }
                if item.status.isTerminal || !Self.carries(item) {
                    if wasCarried && item.status.isTerminal {
                        signals.append((item.handle, item.status == .canceled ? .deskItemCancelled : .deskItemClosed))
                    }
                } else if !wasCarried {
                    if baselined { signals.append((item.handle, .deskItemCreated)) }
                } else if item.status == .blocked, before[item.handle]?.status != .blocked {
                    signals.append((item.handle, .deskItemBlocked))
                }
            }
        })
        if published {
            if !sourceItems.isEmpty {
                do {
                    if try await QueueSourceTime.reconcile(sourceItems, dataRoot: root) { await sourceTimesChanged() }
                } catch {
                    sourceWakes.sourceTimesDirty = true
                    queueFailed("time", MyQueueReady.owner, error.localizedDescription)
                }
            }
            let queueDate = now()
            let index = MyQueueReady.Index(pursuitCandidates, now: queueDate)
            await fileDueReminders(index, at: queueDate, revision: snapshot.revision)
            if let state = snapshot.state { await BodyAwake.shared.keep(state, dataRoot: root) }
            await carriedConditionsChanged()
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
                let targets = Set(readied.compactMap { entry -> String? in
                    if case .desk(let handle)? = entry.step.causalWait?.trigger { return handle }
                    return nil
                })
                if !targets.isEmpty { await releaseCausalMoments(.desk(changed: targets), only: declarations) }
                await reofferQueueMoments()
            }
            if !changedDeskTargets.isEmpty { await releaseCausalMoments(.desk(changed: changedDeskTargets)) }
            await releaseCausalMoments(.time)
            if pursuitReadRevision == snapshot.revision, !isAdmissionClosed, !Task.isCancelled {
                pursuitQueue = await queuePass(index, at: queueDate, context: snapshot.context, revision: snapshot.revision)
            }
            await releaseRowsAlreadyCommitted()
            for (handle, kind) in signals {
                await ingestOrganismSignal(kind: kind, sourceOrgan: "carry." + handle,
                    metadata: ["predictionCorrelationId": .string(handle)],
                    persistSynchronously: false)
            }
            if !isAdmissionClosed {
                await rescheduleResidualRepairDeadline()
            }
        }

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
