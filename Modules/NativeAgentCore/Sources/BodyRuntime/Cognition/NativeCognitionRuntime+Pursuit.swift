import Foundation
import NativeAgentShared
import MacNerves
import MindCore
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+Pursuit.swift` | Observe and retain checked Desk context |

extension NativeCognitionRuntime {
    private static let maximumPursuitCandidates = 8

    /// Keep pursuit reads synchronous so a user turn cannot initiate Desk I/O.
    private func currentPursuitIntent(now: Date) -> (activeTask: String, goal: String)? {
        guard !isAdmissionClosed, pursuitReadRevision == SwiftNativeDeskStore.currentRevision else { return nil }
        let best = pursuitCandidates
            .filter { $0.isPursuit && !$0.status.isTerminal && $0.step?.causalWait == nil }
            .prefix(Self.maximumPursuitCandidates)
            .compactMap { item in DeskPursuitChoice.score(for: item, now: now).map { (item, $0.total) } }
            .max { $0.1 < $1.1 }
        guard let p = best?.0.pursuit else { return nil }
        func bound(_ s: String) -> String { String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) }
        return (activeTask: bound(p.why), goal: bound(p.doneLooksLike))
    }

    /// Subscribe before replay to prevent missed commits; exact-path matching keeps data roots isolated.
    func startPursuitObservationIfNeeded() async {
        guard !isAdmissionClosed, pursuitObservationTask == nil else { return }
        startCognitiveSourceObservations()
        let sourceObservations = sourceWakes
        let deskEvents = EventDeadlinePhysiology.storeAndFileEvents(paths: [
            dataRoot.appendingPathComponent("desk/desk_ops.jsonl"),
            SwiftNativeDeskStore(dataRoot: dataRoot).basePath,
            SwiftNativeDeskStore(dataRoot: dataRoot).archivePath
        ])
        let events = EventDeadlinePhysiology.storeAndFileEvents(paths: [
            dataRoot.appendingPathComponent("workflows/approvals/requests.json")
        ])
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
                }
            } onCancel: {
                sourceObservations.cancelObservations()
            }
        }
        carriedExperienceObservationTask = Task { [weak self, root = dataRoot] in
            let changes = await ExperienceStore.at(root).changes()
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await self?.carriedConditionsChanged()
            }
        }
        // A turn window closing can free the agent: the Desk is read again, what is due for when free comes, and owed moments are judged.
        turnIdleObservationTask = Task { [weak self, root = dataRoot] in
            for await _ in ChatTurnSteering.idleEdges(dataRoot: root) {
                guard !Task.isCancelled else { return }
                await self?.startPursuitRefresh()
                await AdaptiveMemoryPromoter.shared.drainOwedMomentsAtWake()
            }
        }
        await OneClock.at(dataRoot).handle(MyQueueReady.owner) { [weak self] time, occurrence in
            if let handle = time.payload?.objectValue?["causalHandle"]?.stringValue,
               let since = time.payload?.objectValue?["since"]?.stringValue {
                await self?.releaseCausalMoments(.time(handle: handle, since: since, occurrence: occurrence))
                return
            }
            await self?.startPursuitRefresh()
            if time.id == MyQueueReady.owner + ":owed" { await self?.reofferQueueMoments() }
        }
    }

    /// Serialize condition settlement against the live Desk so concurrent completions cannot write stale copies.
    private func carriedConditionsChanged() async {
        guard pursuitCandidates.contains(where: { !$0.status.isTerminal && $0.blockedOn.contains { $0.hasPrefix("exp:") } }) else { return }
        guard !carriedReleaseRunning else { carriedReleaseAgain = true; return }
        carriedReleaseRunning = true
        defer { carriedReleaseRunning = false }
        repeat {
            carriedReleaseAgain = false
            guard !isFlushedForTermination else { return }
            do { try await MyQueueReady.release(items: SwiftNativeDeskStore(dataRoot: dataRoot).liveState().items, dataRoot: dataRoot) }
            catch { ModuleLog(category: "Cognition")("Wait conditions unavailable: %@", error.localizedDescription) }
        } while carriedReleaseAgain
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

    /// Share part wake signal observation; the Desk release note avoids a second arrival ledger.
    public func carriedSignal(_ signal: String, payload: [String: JSONValue]) async {
        guard !isAdmissionClosed, !Task.isCancelled,
              !signal.hasPrefix("schedule:"), !["held", "resumed"].contains(signal) else { return }
        do {
            // System notes name events, never message text; words enter only through their own tainted door.
            let peers = EnginePartWake.signalPeers(payload)
            let summary = !peers.isEmpty || signal.hasPrefix("file.changed:")
                ? "" : (payload["path"]?.stringValue).map { String($0.prefix(160)) } ?? ""
            let root = dataRoot
            if try await MyQueue.releaseSignal(signal, summary: summary, peers: peers,
                canReleaseTainted: { $0.say == nil && ($0.action == nil || EnginePartWake.habitReadsOnly($0, dataRoot: root)) },
                store: SwiftNativeDeskStore(dataRoot: root), at: now()) {
                await startPursuitRefresh()
            }
        } catch {
            ModuleLog(category: "Cognition")("Body signal intention release unavailable: %@", error.localizedDescription)
        }
    }

    private func finishPursuitRefresh() async {
        let root = dataRoot, clock = now
        var published = false
        var signals: [(String, SomaticSignalKind)] = []
        var changedDeskTargets: Set<String> = []
        let snapshot = await pursuitRead.read({
            let task = Task.detached(priority: .utility) {
                // A commit during replay invalidates the read rather than relabelling it.
                let revision = SwiftNativeDeskStore.currentRevision
                let state: DeskState?, readFailure: String?
                do { state = try await SwiftNativeDeskStore(dataRoot: root).liveState(); readFailure = nil }
                catch is CancellationError { state = nil; readFailure = nil }
                catch { state = nil; readFailure = "the Desk could not be read: " + error.localizedDescription }
                let context: MyQueue.Context?, conditionsFailure: String?
                do {
                    if let state {
                        context = try await AgentScreen.queueContext(items: state.items, dataRoot: root, now: clock(), ownTurn: true)
                    } else { context = nil }
                    conditionsFailure = nil
                    // A clean read is the repair: the debt a failed read opened does not outlive it. Settling appends only where one is open.
                    if state != nil {
                        try? await RepairOwed.settle(ExperienceStore.at(root), operation: "queue.conditions",
                            evidence: .init(source: "desk", id: String(describing: revision)))
                    }
                } catch is CancellationError {
                    context = nil; conditionsFailure = nil
                } catch {
                    context = nil
                    conditionsFailure = "queue conditions are unavailable: " + error.localizedDescription
                    // Do not append repeat evidence on every failed refresh or the reader would wake itself.
                    do {
                        if try await RepairOwed.openDebt(ExperienceStore.at(root), operation: "queue.conditions", owner: root.path) == nil {
                            await RepairOwed.owe(root, id: UUID().uuidString, kind: .run, operation: "queue.conditions", owner: root.path,
                                words: "Queue conditions are unavailable: \(error.localizedDescription). Carried work is not admitted from this reading.",
                                tap: "Repair the reported approval or conversation storage, preserving all records.").value
                        }
                    } catch { ModuleLog(category: "Cognition")("Queue condition failure could not be retained: %@", error.localizedDescription) }
                }
                return (state: state, revision: revision, context: context, failure: readFailure ?? conditionsFailure)
            }
            return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        }, publish: { snapshot in
            pursuitReadRevision = nil
            guard !isAdmissionClosed, snapshot.revision == SwiftNativeDeskStore.currentRevision,
                  let state = snapshot.state else { return }
            let before = Dictionary(pursuitCandidates.map { ($0.handle, $0) }, uniquingKeysWith: { first, _ in first })
            let watched = Set(state.items.compactMap { item -> String? in
                guard let entry = MyQueue.causalEntry(item), case .desk(let handle)? = entry.step.causalWait?.trigger else { return nil }
                return handle
            })
            if !watched.isEmpty {
                let live = Dictionary(state.items.filter { watched.contains($0.handle) }.map { ($0.handle, $0.updatedAt) },
                    uniquingKeysWith: { first, _ in first })
                changedDeskTargets = Set(watched.filter { before.isEmpty || before[$0]?.updatedAt != live[$0] })
            }
            pursuitCandidates = state.items
            pursuitCarriedContext = snapshot.context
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
                    signals.append((item.handle, .deskItemCreated))
                } else if item.status == .blocked, before[item.handle]?.status != .blocked {
                    signals.append((item.handle, .deskItemBlocked))
                }
            }
        })
        if published {
            await carriedConditionsChanged()
            if !changedDeskTargets.isEmpty { await releaseCausalMoments(.desk(changed: changedDeskTargets)) }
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
        let intent = currentPursuitIntent(now: now())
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
        item.project == MyQueue.project || item.assignee == "agent"
    }

    /// Accept Desk touch stamps with or without fractional seconds.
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
