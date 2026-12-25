import NativeAgentCore
import MindCore
import DeskCore
import SenseCore
import Dispatch
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnEngine+Intentions.swift` | Check the audience once, then read Desk for waking steps and the queue visible to this turn |

extension TurnEngine {
    struct IntentionsContext: Sendable {
        let subject: String?
        let queue: String
        let focusedAtomIDs: Set<ContextAtomID>
        var activeWork: [String] = []

        static let empty = Self(subject: nil, queue: "", focusedAtomIDs: [])
    }

    struct IntentionsContextUnavailable: Error, LocalizedError {
        let underlying: any Error
        let operation: String
        var errorDescription: String? { underlying.localizedDescription }
    }

    func readIntentions(at now: Date, sessionID: String?, surface: String, turn: Turn) async throws
        -> (context: IntentionsContext, notes: ContextStageNotes) {
        let start = DispatchTime.now().uptimeNanoseconds
        var notes = ContextStageNotes(turn: turn)
        let context: IntentionsContext
        do {
            context = try await intentionsContext(at: now, sessionID: sessionID, surface: surface, trace: &notes.trace, turn: turn)
        } catch let unavailable as IntentionsContextUnavailable {
            try Task.checkCancellation()
            notes.recallUnavailable(unavailable, input: "intentions", operation: unavailable.operation)
            context = .init(subject: nil, queue: "MY QUEUE is unavailable; no queued step was admitted this turn.", focusedAtomIDs: [])
        }
        notes.trace.record(.intentions, since: start)
        return (context, notes)
    }

    private func intentionsContext(at now: Date, sessionID: String?, surface: String, trace: inout ContextStageTrace, turn: Turn) async throws
        -> IntentionsContext {
        guard let dataRoot = remPinsDataRoot else { return .empty }
        let store = DeskStore(dataRoot: dataRoot)
        let audienceStart = DispatchTime.now().uptimeNanoseconds
        let rawSteering = turn.peerSteering?.checkpointSources ?? []
        let agent = [turn.origin?.agent, turn.envelope?.agent]
            .compactMap { $0 }.first { $0 != "self" }
        let another = agent != nil || !rawSteering.isEmpty || turn.originPrincipal.hasPrefix("agent:")
            || SessionConversation.kind(sessionID, dataRoot: dataRoot)?.isPeerConversation == true
        let peerTurn = turn.hasUntrustedSteering(requiringTrustedCaller: another)
        let contacts: [AgentPeerContact]?
        if peerTurn {
            do { contacts = try AgentPeerStore(dataRoot: turn.dataRoot).list() }
            catch {
                nativeLog("Intentions peer resolution: contacts unavailable (%@); no peer intentions disclosed", error.localizedDescription)
                contacts = nil
            }
        } else {
            contacts = nil
        }
        let peers: Set<String>
        if peerTurn, let contacts {
            let steering = rawSteering.map { PeerTrust.principal($0, dataRoot: turn.dataRoot, peers: contacts) }
            let verified = PeerDataTaint.attestedPeerID(turn: turn).map { PeerTrust.principal($0, dataRoot: turn.dataRoot, peers: contacts) }
            let genericAgent = PeerTrust.principal("agent", dataRoot: turn.dataRoot, peers: contacts)
            peers = Set([verified].compactMap { $0 } + steering).subtracting([genericAgent])
        } else {
            peers = []
        }
        if another || peerTurn {
            trace.record(.intentionsAudience, since: audienceStart, of: .intentions)
        }
        let state: DeskState
        do {
            state = try await store.liveState()
        } catch {
            if error is CancellationError { throw error }
            try Task.checkCancellation()
            throw IntentionsContextUnavailable(underlying: error, operation: "desk.intentions")
        }
        let held = MyQueue.entries(state).filter { entry in
            if peerTurn {
                guard let contacts, let origin = entry.step.origin, origin.hasPrefix("agent:") else { return false }
                return peers.contains(PeerTrust.principal(String(origin.dropFirst(6)), dataRoot: turn.dataRoot, peers: contacts))
            }
            return true
        }
        var focused: (handle: String, text: String)?
        if ResidentWorkContext.surfaces.contains(ContextSurface(rawValue: surface)),
           let handle = WorkConversation.handle(sessionID), let item = state.items.first(where: { $0.handle == handle }) {
            let entry = held.first { $0.item.handle == handle && $0.step.causalWait == nil }
            let cause = turn[WorkConversation.Wake.self]?.pursuitReturn
            if !peerTurn || entry != nil || cause != nil && item.isPursuit {
                let condition = entry.map {
                    Self.intentionLine(Self.intentionCondition($0, at: now, person: "the user").words)
                }
                let studio = MakeStudio(dataRoot: dataRoot)
                let films = peerTurn ? studio.films() : await studio.filmsTold()
                if let text = Self.waking(item, condition: condition, in: state, films: films, withPursuit: !peerTurn, cause: cause) {
                    focused = (handle, text)
                }
            }
        }
        let focusedAtomIDs: Set<ContextAtomID> = focused.map { [ResidentWorkContext.atomID(handle: $0.handle)] } ?? []
        guard !turn.looksFresh else { return .init(subject: nil, queue: "", focusedAtomIDs: focusedAtomIDs) }
        let subject = focused?.text
        let personTurn = !peerTurn && turn.originPrincipal == "person"
        lazy var verifiedUser = sessionID.map {
            TurnRunner.isUsersTurn(surface: surface, sessionId: $0, dataRoot: dataRoot, turn: turn)
        } == true
        let review: [DeskItem], usersOwn = personTurn && !another && turn.execution?.transcriptRowKind == nil && verifiedUser
        if usersOwn {
            review = state.items.filter { DeskNextMove.party($0, dataRoot: dataRoot) == .owner }
                .sorted { $0.updatedAt > $1.updatedAt }
        } else {
            review = []
        }
        let reviewing = Set(review.map(\.handle))
        let entries = held.filter { entry in
            guard entry.item.handle != focused?.handle, !reviewing.contains(entry.item.handle) else { return false }
            return !entry.item.isPursuit || !turn.careWakes.contains { entry.item.cares.contains($0.careID) }
        }
        let told = peerTurn ? entries : entries.filter { $0.step.origin == "self" || $0.owedToPerson }
        var due = Set<String>()
        if let sessionID, turn.execution?.transcriptRowKind == nil {
            due = MyQueueReady.dueForTurn(held, in: state, session: sessionID, door: surface,
                personTurn: turn.originPrincipal == "person", verifiedUser: verifiedUser, at: now)
            for entry in held where due.contains(entry.item.handle) && entry.item.isOwnWork && OwnWork.current != .whenever {
                due.remove(entry.item.handle)
                do {
                    let owed = try await Attention.owed(dataRoot: dataRoot)
                    guard !MyQueueReady.owedMoments(owed).contains("queue:" + entry.item.handle) else { continue }
                    try await MyQueueReady.offer(entry.item, occurrence: turn.startedAt, dataRoot: dataRoot)
                } catch {
                    if error is CancellationError { throw error }
                    nativeLog("MY QUEUE: %@ could not keep the matching message: %@", entry.name, error.localizedDescription)
                }
            }
        }
        let waitsOnPerson = !personTurn && told.contains { entry in
            guard entry.itemWaits.isEmpty else { return false }
            switch entry.item.nextMove.when {
            case .userWrites?, .userHere?, .userAway?: return true
            default: return false
            }
        }
        let person: String
        do {
            person = try waitsOnPerson ? Self.personName(dataRoot: dataRoot) : ""
        } catch {
            if error is CancellationError { throw error }
            try Task.checkCancellation()
            throw IntentionsContextUnavailable(underlying: error, operation: "desk.intentions.person_name")
        }
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now
        let whole = sessionID == Attention.stream
        let shown = whole ? told : told.filter { entry in
            if due.contains(entry.item.handle) { return true }
            guard !personTurn else { return false }
            if entry.step.statusIsUnreadable || entry.step.status == .stopped { return true }
            if entry.itemWaits.isEmpty, case .ownTurn? = entry.item.nextMove.when { return true }
            return Self.intentionCondition(entry, at: now, person: "").at.map { $0 < tomorrow } == true
        }
        let moments = shown.map { entry -> (entry: MyQueue.Entry, moment: String, at: Date?) in
            if entry.step.statusIsUnreadable { return (entry, "saved step status unreadable", nil) }
            if due.contains(entry.item.handle) { return (entry, "due now", nil) }
            let waits = entry.itemWaits
            if !waits.isEmpty { return (entry, waits.joined(separator: "; "), nil) }
            if entry.step.status == .stopped {
                return (entry, "stopped: " + (entry.step.reason ?? "reconcile before acting"), nil)
            }
            let condition = Self.intentionCondition(entry, at: now, person: person)
            return (entry, condition.words, condition.at)
        }.sorted {
            let leftDue = due.contains($0.entry.item.handle), rightDue = due.contains($1.entry.item.handle)
            if leftDue != rightDue { return leftDue }
            switch ($0.at, $1.at) {
            case let (left?, right?) where left != right: return left < right
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                if $0.entry.item.updatedAt != $1.entry.item.updatedAt {
                    return $0.entry.item.updatedAt > $1.entry.item.updatedAt
                }
                return $0.entry.item.handle < $1.entry.item.handle
            }
        }
        let room = whole ? moments.count : min(moments.count, 6)
        let later = entries.count - room
        var activeWork = [subject].compactMap { $0 }
        let lines = moments.prefix(room).map { row in
            if due.contains(row.entry.item.handle) {
                let line = MyQueueReady.line(row.entry.item, at: now, dataRoot: dataRoot)
                let item = row.entry.item
                let round = item.takesRounds && !item.opensLook ? WorkRound.making(item, dataRoot: dataRoot) : ""
                let rendered = "- " + row.entry.name + " · due now · " + [line.head, line.rest, round].filter { !$0.isEmpty }.joined(separator: " ")
                activeWork.append(rendered)
                return rendered
            }
            if let rest = OwnWork.rest(row.entry.item) { return "- " + row.entry.name + " · " + rest }
            let line = "- " + row.entry.name + " · " + Self.intentionLine(row.entry.step.words) + " · " + Self.intentionLine(row.moment)
            if !row.entry.itemWaits.isEmpty { return line }
            return line + " · until " + Self.intentionLine(Self.untilWords(row.entry.item))
        }
        let heading = "# What I mean to do (mine; I do what's safe now, and raise one only when it's done, it needs someone, or I'm asked)"
        let dueLater = moments.dropFirst(room).count { due.contains($0.entry.item.handle) }
        let rest = later > 0 ? ["+\(later) more" + (dueLater > 0 ? " (\(dueLater) due now)" : "") + "; queue.list reads them when I need to."] : []
        var queue = lines.isEmpty && rest.isEmpty ? [] : [heading] + lines + rest
        let aimed = usersOwn ? told.filter { $0.item.aim != nil && $0.step.causalWait == nil && !$0.item.isOwnWork }
            .sorted { $0.item.updatedAt > $1.item.updatedAt } : []
        if !aimed.isEmpty {
            queue = Self.beforeTheyGo(aimed, quietSoon: Self.quietSoon(at: now, dataRoot: dataRoot)) + queue
        }
        if !review.isEmpty {
            var waits = ["# Waiting on the user · Check this message against these waits. For an answer or handback, desk.wait {handle,on:\"agent\"}. Otherwise leave it waiting."]
            for item in review.prefix(6) {
                let question = item.blockedReason.trimmedNonEmpty ?? item.summary.trimmedNonEmpty
                let words = String(item.plainTitle.prefix(72)) + (question.map { " · " + $0 } ?? "")
                waits.append("- desk." + item.alias + " · " + Self.intentionLine(NativeContextProjectionText.clean(words)))
            }
            if review.count > 6 { waits.append("+\(review.count - 6) more · desk.read {waiting_on_user:true}") }
            queue = waits + queue
        }
        return .init(subject: subject, queue: queue.joined(separator: "\n"),
            focusedAtomIDs: focusedAtomIDs, activeWork: activeWork)
    }

    private static func beforeTheyGo(_ aimed: [MyQueue.Entry], quietSoon: Bool) -> [String] {
        var lines = ["# My work that goes on without them · If they say good night or are leaving, or this message starts work that will run while they are away: "
            + "follow each to its aim, and ask in this reply, all together, what only they can answer, each with what I'll do if they say nothing. "
            + "Nothing needed, nothing said about it." + (quietSoon ? " They usually stop about now: a moment to look, no reason to speak." : "")]
        for entry in aimed.prefix(6) {
            lines.append("- desk." + entry.item.alias + " · " + intentionLine(NativeContextProjectionText.clean(entry.item.plainTitle))
                + " · until " + intentionLine(NativeContextProjectionText.clean(untilWords(entry.item))))
        }
        if aimed.count > 6 { lines.append("+\(aimed.count - 6) more; queue.list") }
        return lines
    }

    private static func quietSoon(at now: Date, dataRoot: URL) -> Bool {
        guard let rhythm = try? PersonRhythm.load(dataRoot), let zone = TimeZone(identifier: rhythm.timeZone),
              let quiet = rhythm.claims.first(where: { $0.kind == .quiet }) else { return false }
        var calendar = Calendar.current
        calendar.timeZone = zone
        let hour = calendar.component(.hour, from: now)
        return quiet.contains(hour: hour) || quiet.contains(hour: (hour + 1) % 24)
    }

    private static func intentionCondition(_ entry: MyQueue.Entry, at now: Date, person: String)
        -> (words: String, at: Date?) {
        let move = entry.item.nextMove
        if case .event(.cause(.at(let date))) = move { return (MyQueue.shown(date), date) }
        guard let condition = move.when else { return (move.condition, nil) }
        switch condition {
        case .every:
            let next = IntentionClock.next(entry.step, after: now)
            return (next.map(MyQueue.shown) ?? "no next clock moment", next)
        case .at(let date): return (MyQueue.shown(date), date)
        case .afterCard(let card): return ("after card " + card, nil)
        case .userWrites(let door): return ("when \(person) writes" + (door.map { " on " + $0.rawValue } ?? ""), nil)
        case .ownTurn: return ("now", nil)
        case .userHere: return ("when \(person) is here", nil)
        case .userAway: return ("when \(person) steps away", nil)
        case .news(let words): return ("on news about " + words, nil)
        case .signal(let name): return ("on " + name, nil)
        }
    }

    private static func waking(_ item: DeskItem, condition: String?, in state: DeskState, films: [MakeStudio.Film], withPursuit: Bool, cause: Happening?)
        -> String? {
        let decision: MyQueue.PursuitReturn?
        if withPursuit || item.isPursuit, let cause, MyQueue.isPursuitReturn(cause) {
            guard let current = MyQueue.PursuitReturn(item, in: state.items), current.once == cause.once else { return nil }
            decision = current
        } else { decision = nil }
        guard let truth = ResidentWorkContext.truth(item, in: state, films: films, decision: decision == nil ? nil : .review) else { return nil }
        var lines: [ResidentWorkContext.Line] = [("# This conversation's work: desk." + item.alias, "")]
        if decision == nil, let step = item.step {
            lines.append(("The step: ", NativeContextProjectionText.clean(step.words.trimmedNonEmpty ?? item.title)))
            if let condition { lines.append(("When: ", NativeContextProjectionText.clean(condition))) }
            lines.append(("Until: ", untilWords(item)))
            if step.statusIsUnreadable {
                lines.append(("Saved step status unreadable; repair before acting.", ""))
            } else if step.status == .stopped {
                lines.append(("Stopped: ", NativeContextProjectionText.clean(step.reason ?? "no reason was recorded")))
            }
        }
        lines += truth.lines
        if let decision, let pursuit = item.pursuit {
            let ended = decision.lane
            lines.append(("Abandon when: ", NativeContextProjectionText.clean(pursuit.aim.unless ?? "")))
            lines.append(("Last step desk." + ended.alias + " (" + ended.status.rawValue + "): ",
                          NativeContextProjectionText.clean(ended.step?.words.trimmedNonEmpty ?? ended.title)))
            lines.append(("Recorded outcome: ", NativeContextProjectionText.clean(decision.outcome.trimmedNonEmpty ?? ended.status.rawValue)))
        }
        if withPursuit, let lane = item.laneOf, let pursuit = state.items.first(where: { $0.handle == lane }), let held = pursuit.pursuit {
            lines.append(("Part of pursuit: ", "desk." + pursuit.alias + " — " + NativeContextProjectionText.clean(pursuit.title)
                + " (" + pursuit.status.rawValue + ")"))
            if let purpose = pursuit.summary.map(NativeContextProjectionText.clean), !purpose.isEmpty {
                lines.append(("Pursuit purpose: ", purpose))
            }
            lines.append(("Pursuit why: ", NativeContextProjectionText.clean(held.why)))
            lines.append(("Pursuit done when: ", NativeContextProjectionText.clean(held.aim.met)))
            lines.append(("Pursuit abandon when: ", NativeContextProjectionText.clean(held.aim.unless ?? "")))
        }
        return ResidentWorkContext.fitted(lines)
    }

    private static func untilWords(_ item: DeskItem) -> String {
        if let aim = item.step?.aim ?? item.aim { return aim.met }
        return switch item.step?.ends ?? .once {
        case .once: "done once"
        case .standing: "I let it go"
        case .time(let date): MyQueue.shown(date)
        }
    }

    private static func personName(dataRoot: URL) throws -> String {
        try MemoryRecallQueryExpansion.names(storeDirectory: dataRoot.appendingPathComponent("memory", isDirectory: true)).user ?? "the user"
    }

    private static func intentionLine(_ words: String) -> String {
        let line = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 140 ? String(line.prefix(139)) + "…" : line
    }
}
