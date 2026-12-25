import Foundation
import NativeAgentShared
import MindCore
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
// Blueprint: | `NativeCognitionRuntime+QueueCausalRelease.swift` | Release exact causal waits with readiness checked against the current items |

extension NativeCognitionRuntime {
    private static let rowArrived = "row"

    enum CausalEdge: Sendable {
        case time
        case happening(Experience)
        case desk(changed: Set<String>)
        case row(Experience)
    }

    func committed(_ row: Experience) async {
        guard (row.happening?.summaries ?? 0) == 0 else { return }
        for entry in pursuitCandidates.compactMap(MyQueue.causalEntry) {
            guard let wait = entry.step.causalWait, case .row(let shape) = wait.trigger, shape.rows.contains(row.kind),
                  let since = DeskClock.parseISO(wait.since) else { continue }
            let declaration = MyQueue.causalPrefix(entry.item.handle, wait)
            do {
                guard try await DeskWaitReading.came(shape, in: row, since: since, dataRoot: dataRoot) != nil else { continue }
                rowsLookedFor.remove(declaration)
                await releaseCausalMoments(.row(row), only: [declaration])
            } catch {
                rowsLookedFor.remove(declaration)
                nativeLog("Whether a committed row is one work waits for could not be read: %@", error.localizedDescription)
            }
        }
    }

    func releaseRowsAlreadyCommitted() async {
        let waits = pursuitCandidates.compactMap(MyQueue.causalEntry).compactMap { entry -> (declaration: String, row: DeskWaitRow, since: Date)? in
            guard let wait = entry.step.causalWait, case .row(let row) = wait.trigger, let since = DeskClock.parseISO(wait.since) else { return nil }
            return (MyQueue.causalPrefix(entry.item.handle, wait), row, since)
        }
        rowsLookedFor.formIntersection(waits.map(\.declaration))
        for wait in waits where !rowsLookedFor.contains(wait.declaration) {
            guard !isAdmissionClosed, !Task.isCancelled else { return }
            do {
                let rows: [Experience] = if let send = wait.row.send { try await ExperienceStore.at(dataRoot).experience(send).map { [$0] } ?? [] }
                    else { try await ExperienceStore.at(dataRoot).committedRows(of: wait.row.rows, naming: DeskWaitReading.searched(wait.row),
                        since: NativeTimestampFormat.fractionalZulu(wait.since)) }
                var arrived: Experience?
                for row in rows where arrived == nil {
                    if try await DeskWaitReading.came(wait.row, in: row, since: wait.since, dataRoot: dataRoot) != nil { arrived = row }
                }
                if let arrived {
                    await releaseCausalMoments(.row(arrived), only: [wait.declaration])
                    let committed = try await ExperienceStore.at(dataRoot).latestMomentOccurrences(subjects: [String(wait.declaration.dropLast())])
                    guard !committed.isEmpty else { continue }
                }
                rowsLookedFor.insert(wait.declaration)
            } catch is CancellationError { return }
            catch {
                queueFailed("row", MyQueueReady.owner, "Whether a row that work waits for has already come could not be read: "
                    + error.localizedDescription + ". The next Desk refresh looks again.")
            }
        }
    }

    func releaseCausalMoments(_ edge: CausalEdge, only declarations: Set<String>? = nil) async {
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        let revision = DeskStore.currentRevision
        let store = DeskStore(dataRoot: dataRoot)
        do {
            let items: [DeskItem]
            if pursuitReadRevision == revision {
                items = pursuitCandidates
            } else {
                items = try await store.liveState().items
            }
            let at = now()
            let candidates = items.compactMap(MyQueue.causalEntry).filter { entry in
                guard !MyQueue.isOver(entry, at: at) else { return false }
                guard let declarations else { return true }
                return entry.step.causalWait.map { declarations.contains(MyQueue.causalPrefix(entry.item.handle, $0)) } == true
            }
            guard !candidates.isEmpty else { return }
            let targets: [String: DeskItem]
            let archive: [String: ArchiveRecord]
            if case .desk(let changed) = edge {
                targets = Dictionary(items.filter { changed.contains($0.handle) }.map { ($0.handle, $0) },
                    uniquingKeysWith: { first, _ in first })
                if changed.contains(where: { targets[$0] == nil }) {
                    let reading = await store.archiveReading()
                    if let issue = reading.issue { queueFailed("archive", MyQueueReady.owner, issue) }
                    archive = Dictionary(reading.records.map { ($0.handle, $0) },
                        uniquingKeysWith: { _, last in last })
                } else { archive = [:] }
            } else {
                targets = [:]
                archive = [:]
            }
            lazy var plan = DeskSequencing.compute(items: items, now: at)
            for entry in candidates {
                guard !isAdmissionClosed, !Task.isCancelled,
                      let wait = entry.step.causalWait, let filed = DeskClock.parseISO(wait.since) else { return }
                let cause: String, result: String
                var source: String?
                var news = "What you waited for came: \(wait.trigger.words)."
                var authority = entry.step
                switch (wait.trigger, edge) {
                case (.at, .time):
                    guard let fired = try await MyQueue.firedTimeCause(entry, dataRoot: dataRoot) else { continue }
                    guard !isAdmissionClosed, !Task.isCancelled, revision == DeskStore.currentRevision else { return }
                    cause = fired
                    result = fired
                case let (.happening(kind, subject), .happening(experience)):
                    guard var happening = experience.happening, happening.kind == kind, happening.subject == subject, happening.canAnswer,
                          !AgentConversationStore.carriesNoReply(happening), DeskClock.parseISO(experience.at).map({ $0 > filed }) == true else { continue }
                    if let letters = happening.letters, letters.count == 1 {
                        news += try Self.readOriginal(letters[0])
                    }
                    cause = experience.id
                    source = experience.id
                    authority.narrow(peers: (happening.peers ?? []) + (experience.steeredBy ?? []), elevated: happening.elevated ?? [],
                                     access: happening.taskAccess)
                    happening.once = ""
                    happening.settled = nil
                    happening.cause = nil
                    result = try JSONValue.fromEncodable(happening).serializedSHA256()
                case let (.desk(handle), .desk(changed)):
                    guard changed.contains(handle) else { continue }
                    if let target = targets[handle] {
                        if let step = target.step { authority.narrow(peers: step.peers, elevated: step.elevated, access: step.fileAccessCeiling) }
                        cause = target.updatedAt
                        result = try MyQueue.deskResult(target)
                    } else if let target = archive[handle] {
                        for case .step(let step) in target.refs.map(\.kind) {
                            authority.narrow(peers: step.peers, elevated: step.elevated, access: step.fileAccessCeiling)
                        }
                        cause = target.closedAt
                        result = MyQueue.deskTerminalResult(target.finalStatus.rawValue)
                    } else { continue }
                    guard DeskClock.parseISO(cause).map({ $0 > filed }) == true else { continue }
                case let (.row(shape), .row(row)):
                    guard let arrival = try await DeskWaitReading.came(shape, in: row, since: filed, dataRoot: dataRoot) else { continue }
                    if case .closed(let said) = arrival { news = "\(said): \(wait.trigger.words)." }
                    if case .job(let id, let state) = arrival {
                        news = "Job returned (\(state.rawValue)). Check the result with agent.read {job:\"\(id)\"}."
                    }
                    if let send = shape.send, let who = shape.who { news += " Read it: " + HeldSends.readCall(send, agent: who) + "." }
                    if let letters = row.happening, let index = shape.letter(in: letters), let text = letters.passage(index) {
                        news += " " + text + (try Self.readOriginal(letters.letters?[index]))
                    }
                    cause = row.id
                    source = row.id
                    if shape.kind != .answer, shape.send == nil {
                        authority.narrow(peers: (row.happening?.peers ?? []) + (row.steeredBy ?? []), elevated: row.happening?.elevated ?? [],
                                         access: row.happening?.taskAccess)
                    }
                    result = Self.rowArrived
                default: continue
                }
                guard plan.byHandle[entry.item.handle]?.isReady == true else { continue }
                if wait.sourceTime != nil {
                    guard revision == DeskStore.currentRevision, await sourceTimeReady(entry.item) else { continue }
                    if wait.sourceTime?.lost != nil { news = "The wait ended early." }
                }
                let root = dataRoot, item = entry.item
                let prefix = MyQueue.causalPrefix(item.handle, wait)
                let key = "queue:" + item.handle
                let line = MyQueueReady.line(item, at: at, dataRoot: root)
                let evidence = source.map { " Record: " + $0 + "." } ?? ""
                let moment = Happening(.moment, subject: key, door: key, who: "self", words: line.head,
                    once: prefix + SHA256Hex.of(utf8: cause), route: WorkConversation.id(item.handle), peers: authority.peers, elevated: authority.elevated,
                    shows: news + evidence + " " + line.rest,
                    cause: item.step?.turn, taskRange: line.taskRange, taskAccess: authority.fileAccessCeiling)
                await Attention.postCausalMoment(moment, prefix: prefix, result: result, baseline: wait.baseline,
                                                 source: source, dataRoot: root).value
            }
        } catch is CancellationError {
            return
        } catch {
            queueFailed("causal", MyQueueReady.owner, "A declared cause could not be checked: " + error.localizedDescription)
        }
    }

    func offerPursuitReturn(_ decision: MyQueue.PursuitReturn, admission: MomentAdmission) async -> Bool {
        let store = ExperienceStore.at(dataRoot)
        let item = admission.moment.item
        let id = Happening.id(once: decision.once)
        do {
            if let existing = try await store.experience(id) {
                if existing.isOpen, await admits(admission) { await open([existing]) }
                return true
            }
            var authority = decision.authority
            let closing: [String]
            if let saved = decision.closingSources {
                closing = saved
            } else {
                closing = try await store.deskClosingSources(handle: decision.lane.handle, operation: decision.opID,
                    since: DeskClock.parseISO(decision.lane.openedAt) ?? decision.occurrence)
            }
            authority.narrow(peers: closing, elevated: [], access: nil)
            guard await admits(admission) else { return true }
            let key = "queue:" + item.handle
            let moment = Happening(.moment, subject: key, door: key, who: "self",
                words: "The last step of your pursuit desk.\(item.alias) ended. desk.\(decision.lane.alias) is \(decision.lane.status.rawValue).",
                once: decision.once, route: WorkConversation.id(item.handle), peers: authority.peers, elevated: authority.elevated,
                shows: "Decide whether to continue with a new step (lane_of desk.\(item.alias)), name a wait, finish the pursuit, let it go or tell the user.",
                cause: item.step?.turn, taskAccess: authority.fileAccessCeiling)
            await Attention.postCausalMoment(moment, prefix: decision.prefix, result: decision.opID, baseline: nil,
                                             source: nil, dataRoot: dataRoot).value
            return try await store.experience(id) != nil
        } catch {
            queueFailed("causal", MyQueueReady.owner, "The pursuit's last step could not be checked: " + error.localizedDescription)
            return false
        }
    }
}
