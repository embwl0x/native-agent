import Foundation
import NativeAgentShared
import MindCore
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
// Blueprint: | `NativeCognitionRuntime+QueueCausalRelease.swift` | Release causal waits against current readiness, weighing only subjects the message reader never considered |

extension NativeCognitionRuntime {
    private static let rowArrived = "row"

    enum CausalEdge: Sendable {
        case time
        case review
        case ended([Experience])
        case note(String)
        case happening(Experience)
        case desk(changed: Set<String>)
        case row(Experience)
    }

    func committed(_ row: Experience) async {
        guard (row.happening?.summaries ?? 0) == 0 else { return }
        for entry in pursuitCandidates.compactMap(MyQueue.causalEntry) {
            guard let wait = entry.step.causalWait, let since = DeskClock.parseISO(wait.since) else { continue }
            let declaration = MyQueue.causalPrefix(entry.item.handle, wait)
            do {
                for shape in wait.trigger.rows where shape.rows.contains(row.kind) {
                    guard try await roomArrival(shape, entry: entry, row: row, since: since, afterRow: wait.sinceRow) else { continue }
                    rowsLookedFor.remove(declaration)
                    await releaseCausalMoments(.row(row), only: [declaration])
                    break
                }
            } catch {
                rowsLookedFor.remove(declaration)
                if wait.trigger.needsReview { causalReplays.insert(declaration) }
                nativeLog("Whether a committed row is one work waits for could not be read: %@", error.localizedDescription)
            }
        }
    }

    private func roomArrival(_ shape: DeskWaitRow, entry: MyQueue.Entry, row: Experience, since: Date, afterRow: Int64?) async throws -> Bool {
        guard try await DeskWaitReading.came(shape, in: row, since: since, afterRow: afterRow, dataRoot: dataRoot) != nil else { return false }
        guard let wait = entry.step.causalWait, let declaration = Self.declaration(entry) else { return false }
        if let end = wait.trigger.time, shape.hearsWords, DeskClock.parseISO(row.at).map({ $0 > end }) == true { return false }
        let singleSubject = shape.subject != nil && !wait.trigger.needsReview
        if row.kind == .heard, shape.subject != nil || HeardPromises.authorized(entry.step, for: row, in: dataRoot),
           HeardPromises.hold(declaration, for: row.id, in: dataRoot, subject: singleSubject, release: { [weak self] in
               await self?.releaseHeard(row, declaration: declaration, subject: singleSubject)
           }) { return false }
        guard shape.subject != nil else { return true }
        guard let words = receivedWords(row).trimmedNonEmpty else { return false }
        if row.kind == .heard { return try await subjectArrival(row, words: words, declaration: declaration) }
        let chosen = try await ResidentWorkContext.chosen([entry], hearing: words, by: contextFlow, dataRoot: dataRoot)
        guard let result = chosen[entry.item.handle] else { throw PersistenceCoreError.ioFailure("The message wait could not be weighed.") }
        return result
    }

    private func subjectArrival(_ row: Experience, words: String, declaration: String) async throws -> Bool {
        while let reading = weighingSubjects[row.id] {
            await reading.park()
            try Task.checkCancellation()
        }
        let reading = ScopedWaiter()
        weighingSubjects[row.id] = reading
        defer {
            weighingSubjects[row.id] = nil
            reading.resume()
        }
        let known = try await HeardPromises.decisions(for: row.id, in: dataRoot)
        if let prior = known[declaration] { return prior == .release }
        let desk = try await DeskStore(dataRoot: dataRoot).liveState()
        let matches = await HeardPromises.matches(row, in: desk, root: dataRoot, authorizedOnly: false, excluding: known)
        let subjects = matches.topics.compactMap(Self.declaration).map { String($0.dropLast()) }
        let fired = try await ExperienceStore.at(dataRoot).latestMomentOccurrences(subjects: subjects)
        let pending = matches.topics.filter { entry in
            guard let key = Self.declaration(entry) else { return false }
            return fired[String(key.dropLast())] == nil && !HeardPromises.holds(key, in: dataRoot)
        }
        guard pending.contains(where: { Self.declaration($0) == declaration }) else { return false }
        let decisions = try await HeardPromises.weigh(pending, words: words, id: row.id, in: dataRoot, flow: contextFlow, selected: .release)
        guard let result = decisions[declaration] else { throw PersistenceCoreError.ioFailure("The message wait could not be weighed.") }
        return result == .release
    }

    private func releaseHeard(_ row: Experience, declaration: String, subject: Bool) async {
        rowsLookedFor.remove(declaration)
        if subject { await releaseRowsAlreadyCommitted(only: declaration) }
        else { await releaseCausalMoments(.row(row), only: [declaration]) }
    }

    private func receivedWords(_ row: Experience) -> String? {
        guard let news = row.happening else { return row.face?.words }
        if news.once.hasPrefix("reply:"), let id = news.cause,
           let answer = HeldSends(dataRoot: dataRoot).read(id).answered { return answer.text }
        return news.shows ?? news.heard
    }

    func committedRow(_ row: DeskWaitRow, entry: MyQueue.Entry, since: Date, afterRow: Int64?) async throws -> Experience? {
        let store = ExperienceStore.at(dataRoot)
        let rows: [Experience] = if let send = row.send { try await store.experience(send).map { [$0] } ?? [] }
            else { try await store.committedRows(of: row.rows, naming: DeskWaitReading.searched(row),
                since: NativeTimestampFormat.fractionalZulu(since), afterRow: afterRow) }
        for candidate in rows {
            if try await roomArrival(row, entry: entry, row: candidate, since: since, afterRow: afterRow) { return candidate }
        }
        return nil
    }

    func releaseRowsAlreadyCommitted(only requested: String? = nil) async {
        let launched = try? NativeAgentBuildIdentity.current.firstLaunch(root: dataRoot, at: now())
        let waits = pursuitCandidates.compactMap(MyQueue.causalEntry).compactMap { entry -> (declaration: String, row: DeskWaitRow, entry: MyQueue.Entry, since: Date, afterRow: Int64?)? in
            guard let wait = entry.step.causalWait, case .row(let row) = wait.trigger, var since = DeskClock.parseISO(wait.since) else { return nil }
            if entry.step.declaredWait == nil, wait.sinceRow == nil, let launched { since = max(since, launched) }
            return (MyQueue.causalPrefix(entry.item.handle, wait), row, entry, since, wait.sinceRow)
        }
        rowsLookedFor.formIntersection(waits.map(\.declaration))
        for wait in waits where (requested == nil || requested == wait.declaration) && !rowsLookedFor.contains(wait.declaration) {
            guard !isAdmissionClosed, !Task.isCancelled else { return }
            do {
                let arrived = try await committedRow(wait.row, entry: wait.entry, since: wait.since, afterRow: wait.afterRow)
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
                guard !MyQueue.isOver(entry, at: at), let wait = entry.step.causalWait,
                      edge.concerns(wait.trigger) else { return false }
                guard let declarations else { return true }
                return entry.step.causalWait.map { declarations.contains(MyQueue.causalPrefix(entry.item.handle, $0)) } == true
            }
            guard !candidates.isEmpty else { return }
            let targets: [String: DeskItem]
            let archive: [String: ArchiveRecord]
            let changed = Set(candidates.flatMap { $0.step.causalWait?.trigger.targets ?? [] })
            if !changed.isEmpty {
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
                guard plan.byHandle[entry.item.handle]?.isReady == true else { continue }
                let trigger: DeskStep.CausalWait.Trigger, arrived: CausalEdge
                if case .time = edge, try await MyQueue.firedTimeCause(entry, dataRoot: dataRoot) == nil { continue }
                if wait.trigger.needsReview {
                    do {
                        guard let first = try await firstArrival(entry, wait: wait, since: filed, targets: targets, archive: archive) else { continue }
                        (trigger, arrived) = first
                    } catch {
                        causalReplays.insert(MyQueue.causalPrefix(entry.item.handle, wait))
                        queueFailed("causal", entry.item.handle, error.localizedDescription)
                        continue
                    }
                } else {
                    (trigger, arrived) = (wait.trigger, edge)
                }
                let declaration = MyQueue.causalPrefix(entry.item.handle, wait)
                guard !HeardPromises.holds(declaration, in: dataRoot) else { continue }
                if case .note(let words) = arrived, HeardPromises.hold(entry, note: words, in: dataRoot, release: { [weak self] in
                    await self?.releaseCausalMoments(.review, only: [declaration])
                }) { continue }
                var news = "What you waited for came: \(trigger.words)."
                var authority = entry.step
                switch (trigger, arrived) {
                case (.at, .time):
                    cause = wait.since
                    result = wait.since
                case (.settled, .ended(let records)):
                    for record in records {
                        authority.narrow(peers: (record.steeredBy ?? []) + (record.happening?.peers ?? []), elevated: record.happening?.elevated ?? [],
                                         access: record.kind == .heard ? record.heardAccess : record.happening?.taskAccess)
                    }
                    source = records.first?.id
                    cause = wait.since
                    result = wait.since
                case (.signal, .note(let words)), (.news, .note(let words)):
                    news += " " + words
                    cause = wait.since
                    result = wait.since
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
                case let (.desk(handle), .desk(changed)), let (.settled(handle), .desk(changed)):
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
                    guard let arrival = try await DeskWaitReading.came(shape, in: row, since: filed, afterRow: wait.sinceRow, dataRoot: dataRoot) else { continue }
                    if case .closed(let said) = arrival { news = "\(said): \(trigger.words)." }
                    if case .job(let id, let state) = arrival {
                        news = "Job returned (\(state.rawValue)). Check the result with agent.read {job:\"\(id)\"}."
                    }
                    if let send = shape.send, let who = shape.who { news += " Read it: " + HeldSends.readCall(send, agent: who) + "." }
                    if let letters = row.happening, let index = shape.letter(in: letters), let text = letters.passage(index) {
                        news += " " + text + (try Self.readOriginal(letters.letters?[index]))
                    }
                    if shape.userMessage, let words = row.face?.words {
                        news = (words.isEmpty ? "The user sent a message. " : "The user wrote " + EvidenceFrame.quoted(words)) + news
                    } else if shape.hearsWords, let words = receivedWords(row) {
                        news += " Their words were " + EvidenceFrame.quoted(words)
                    } else if shape.kind == .answer, case .came = arrival, let words = try await AgentScreen.cardAnswer(row, dataRoot: dataRoot) {
                        news = "The user's decision was " + EvidenceFrame.quoted(words) + news
                    }
                    cause = row.id
                    source = row.id
                    if shape.send == nil {
                        var peers = (row.happening?.peers ?? []) + (row.steeredBy ?? [])
                        if row.kind == .heard, let author = row.attribution, author.isCorrespondent, author.speaker != .owner {
                            peers.append(author.speakerKey)
                        }
                        authority.narrow(peers: peers, elevated: row.happening?.elevated ?? [],
                                         access: row.kind == .heard ? row.heardAccess : row.happening?.taskAccess)
                    }
                    result = Self.rowArrived
                default: continue
                }
                if let action = entry.step.actionText { news += " The planned action is " + action }
                guard !isAdmissionClosed, !Task.isCancelled else { return }
                if (wait.trigger.needsReview || trigger.rows.contains(where: { $0.subject != nil })), revision != DeskStore.currentRevision {
                    causalReplays.insert(MyQueue.causalPrefix(entry.item.handle, wait))
                    await startPursuitRefresh()
                    continue
                }
                if case .time = arrived, wait.sourceTime != nil {
                    guard await sourceTimeReady(entry.item), revision == DeskStore.currentRevision else { continue }
                    if let source = wait.sourceTime, source.lost != nil { news = "The wait ended early because " + source.reason() + "." }
                }
                let root = dataRoot, item = entry.item
                let prefix = MyQueue.causalPrefix(item.handle, wait)
                let winning = wait.trigger.choices.firstIndex(of: trigger)
                let shared = wait.trigger.choices.count > 1
                let outcome = shared ? winning.map { "first:" + String($0) } ?? result : result
                let key = "queue:" + item.handle
                let line = MyQueueReady.line(item, at: at, dataRoot: root, arrival: trigger)
                let evidence = source.map { " Record: " + $0 + "." } ?? ""
                let moment = Happening(.moment, subject: key, door: key, who: "self", words: line.head,
                    once: prefix + SHA256Hex.of(utf8: wait.trigger.needsReview ? wait.since : cause), route: WorkConversation.id(item.handle), peers: authority.peers, elevated: authority.elevated,
                    shows: news + evidence + " " + line.rest,
                    cause: item.step?.turn, taskRange: line.taskRange, taskAccess: authority.fileAccessCeiling)
                await Attention.postCausalMoment(moment, prefix: prefix, result: outcome, baseline: wait.baseline,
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

extension NativeCognitionRuntime {
    func releaseRoomLosses(_ entries: [MyQueue.Entry], revision: UInt64) async {
        let root = dataRoot
        guard let across = try? MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: root) else { return }
        let groups = Dictionary(grouping: entries) { across ? "" : $0.step.session ?? "" }
        var changes: [(DeskItem, DeskStep)] = []
        var losses: [(MyQueue.Entry, String, String, DeskStep)] = []
        for group in groups.values {
            guard !Task.isCancelled, !isAdmissionClosed else { return }
            guard group.contains(where: { $0.step.needs.flatMap(DeskRoom.Declaration.init)?.hasTime == true }),
                  let room = await QueueSourceTime.readRoom(group, root: root) else { continue }
            for entry in group {
                var step = entry.step
                let involved = room.answer.conflict.contains { $0.hasPrefix(entry.name + "/") }
                let prior = step.room
                let loss: String?
                if involved, prior?.scope == room.scope {
                    loss = prior?.fits == true ? UUID().uuidString : prior?.loss
                } else { loss = nil }
                step.room = DeskRoom.Standing(scope: room.scope, fits: room.answer.fits, loss: loss)
                if step.room != prior { changes.append((entry.item, step)) }
                else if let loss {
                    for other in group { step.narrow(peers: [], elevated: [], access: other.step.fileAccessCeiling) }
                    losses.append((entry, loss, room.cause, step))
                }
            }
        }
        guard !Task.isCancelled, !isAdmissionClosed, !sourceWakes.sourceTimesDirty,
              (try? MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: root)) == across else { return }
        guard revision == DeskStore.currentRevision, pursuitReadRevision == revision else {
            sourceWakes.sourceTimesDirty = true
            pursuitRefreshQueued = true
            return
        }
        if !changes.isEmpty {
            do {
                try await MyQueue.reviseTimes(changes, store: DeskStore(dataRoot: root), revision: revision)
                pursuitRefreshQueued = true
                if !losses.isEmpty { sourceWakes.sourceTimesDirty = true }
            } catch {
                sourceWakes.sourceTimesDirty = true
                queueFailed("time", MyQueueReady.owner, error.localizedDescription)
            }
            return
        }
        guard !losses.isEmpty else { return }
        let at = now()
        let index = MyQueueReady.Index(pursuitCandidates, now: at)
        for (entry, loss, cause, authority) in losses {
            guard !Task.isCancelled, !isAdmissionClosed, !sourceWakes.sourceTimesDirty,
                  revision == DeskStore.currentRevision, pursuitReadRevision == revision else { return }
            let item = entry.item
            guard !item.waitsOnParty, index.isReady(item), !MyQueue.isOver(entry, at: at) else { continue }
            let key = "queue:" + item.handle
            let prefix = MyQueue.roomPrefix(item.handle)
            let line = MyQueueReady.roomLossLine(item)
            let moment = Happening(.moment, subject: key, door: key, who: "self", words: line.head,
                once: prefix + loss, route: WorkConversation.id(item.handle), peers: entry.step.peers, elevated: entry.step.elevated,
                shows: cause + MyQueueReady.provenance(entry.step, dataRoot: root),
                cause: entry.step.turn, taskRange: line.taskRange, taskAccess: authority.fileAccessCeiling)
            await Attention.postCausalMoment(moment, prefix: prefix, result: loss, baseline: nil, source: nil, dataRoot: root).value
        }
    }
}
