import NativeAgentCore
import MindCore
import DeskCore
import SenseCore
import Dispatch
import Foundation
import NativeAgentShared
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
        let owner: String
        var errorDescription: String? { underlying.localizedDescription }
    }

    func readIntentions(_ gathering: ContextGathering, sessionID: String?, surface: String, turn: Turn) async throws -> IntentionsContext {
        let start = DispatchTime.now().uptimeNanoseconds
        defer { gathering.trace.record(.intentions, since: start, of: .contextBase) }
        do {
            return try await intentionsContext(gathering, sessionID: sessionID, surface: surface, turn: turn)
        } catch let unavailable as IntentionsContextUnavailable {
            try Task.checkCancellation()
            if (unavailable.underlying as? DeskError)?.needsJournalRepair == true {
                gathering.noteRecallUnavailable(unavailable, input: "intentions", operation: unavailable.operation, owner: unavailable.owner,
                    repairCall: DeskRepairAction.nextCall, repairLever: DeskError.repairAction)
            } else {
                gathering.noteRecallUnavailable(unavailable, input: "intentions", operation: unavailable.operation, owner: unavailable.owner)
            }
            return .init(subject: nil, queue: "MY QUEUE is unavailable; no queued step was admitted this turn.", focusedAtomIDs: [])
        }
    }

    func intentionsContext(_ gathering: ContextGathering, sessionID: String?, surface: String, turn: Turn) async throws -> IntentionsContext {
        guard let dataRoot = remPinsDataRoot else { return .empty }
        let store = DeskStore(dataRoot: dataRoot)
        if gathering.rehearsing {
            _ = try await store.replayedStateUnlocked(remember: true)
            return .empty
        }
        let now = gathering.currentTurnClock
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
            gathering.trace.record(.intentionsAudience, since: audienceStart, of: .intentions)
        }
        let state: DeskState
        do {
            state = try await store.liveState()
        } catch {
            if error is CancellationError { throw error }
            try Task.checkCancellation()
            throw IntentionsContextUnavailable(underlying: error, operation: "desk.intentions", owner: store.opsPath.path)
        }
        RepairOwed.settle(dataRoot, operation: "desk.intentions",
            evidence: .init(source: store.opsPath.path, id: "liveState"))
        let held = MyQueue.entries(state).filter { entry in
            guard entry.step.causalWait == nil else { return false }
            if peerTurn {
                guard let contacts, let origin = entry.step.origin, origin.hasPrefix("agent:") else { return false }
                return peers.contains(PeerTrust.principal(String(origin.dropFirst(6)), dataRoot: turn.dataRoot, peers: contacts))
            }
            return entry.step.origin == "self" || entry.owedToPerson
        }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "'next' EEE HH:mm"
        let focused: [(handle: String, text: String)]
        if ResidentWorkContext.surfaces.contains(ContextSurface(rawValue: surface)) {
            let cause = turn[MindStream.CausalThoughtAdmission.self]?.happening.happening
            let returning = cause.map(MyQueue.isPursuitReturn) == true
            let items = MindStream.wakingStepHandles(turn).compactMap { handle -> (item: DeskItem, condition: String?)? in
                let entry = held.first { $0.item.handle == handle }
                guard let item = state.items.first(where: { $0.handle == handle }),
                      !peerTurn || entry != nil || returning && item.isPursuit else { return nil }
                let condition = entry.map {
                    Self.intentionLine(Self.intentionCondition($0, at: now, person: "the user", format: format).words)
                }
                return (item, condition)
            }
            focused = Self.wakingSections(items, in: state, withPursuit: !peerTurn, cause: cause)
        } else {
            focused = []
        }
        let subject = focused.isEmpty ? nil : focused.map(\.text).joined(separator: "\n\n")
        let focusedHandles = Set(focused.map(\.handle))
        let personTurn = !peerTurn && turn.originPrincipal == "person"
        lazy var verifiedUser = sessionID.map {
            TurnRunner.isUsersTurn(surface: surface, sessionId: $0, dataRoot: dataRoot, turn: turn)
        } == true
        let review: [DeskItem]
        if personTurn, !another, turn.execution?.transcriptRowKind == nil, verifiedUser {
            review = state.items.filter { DeskNextMove.party($0, dataRoot: dataRoot) == .owner }
                .sorted { $0.updatedAt > $1.updatedAt }
        } else {
            review = []
        }
        let reviewing = Set(review.map(\.handle))
        let entries = held.filter { !focusedHandles.contains($0.item.handle) && !reviewing.contains($0.item.handle) }
        let due: Set<String>
        if let sessionID, turn.execution?.transcriptRowKind == nil {
            due = MyQueueReady.dueForTurn(entries, in: state, session: sessionID, door: surface,
                personTurn: turn.originPrincipal == "person",
                verifiedUser: verifiedUser,
                carrying: turn.envelope?.workIdentity, at: now)
        } else {
            due = []
        }
        let waitsOnPerson = !personTurn && entries.contains { entry in
            guard entry.itemWaits.isEmpty else { return false }
            switch entry.item.nextMove.when {
            case .userWrites?, .userHere?, .userAway?: return true
            default: return false
            }
        }
        let person: String
        let profile = dataRoot.appendingPathComponent("memory/profile.json").path
        do {
            person = try waitsOnPerson ? Self.personName(dataRoot: dataRoot) : ""
            if waitsOnPerson {
                RepairOwed.settle(dataRoot, operation: "desk.intentions.person_name",
                    evidence: .init(source: profile, id: "names"))
            }
        } catch {
            if error is CancellationError { throw error }
            try Task.checkCancellation()
            throw IntentionsContextUnavailable(underlying: error, operation: "desk.intentions.person_name", owner: profile)
        }
        let moments = entries.map { entry -> (entry: MyQueue.Entry, moment: String, at: Date?) in
            if entry.step.statusIsUnreadable { return (entry, "saved step status unreadable", nil) }
            if due.contains(entry.item.handle) { return (entry, "due now", nil) }
            let waits = entry.itemWaits
            if !waits.isEmpty { return (entry, waits.joined(separator: "; "), nil) }
            if entry.step.status == .stopped {
                return (entry, "stopped: " + (entry.step.reason ?? "reconcile before acting"), nil)
            }
            let condition = Self.intentionCondition(entry, at: now, person: person, format: format)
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
        let shown = personTurn ? moments.filter { due.contains($0.entry.item.handle) } : moments
        let later = moments.count - min(shown.count, 6)
        var activeWork = [subject].compactMap { $0 }
        let lines = shown.prefix(6).map { row in
            if due.contains(row.entry.item.handle) {
                let line = MyQueueReady.line(row.entry.item, at: now, dataRoot: dataRoot)
                let rendered = "- " + row.entry.name + " · due now · " + line.head + " " + line.rest
                activeWork.append(rendered)
                return rendered
            }
            let line = "- " + row.entry.name + " · " + Self.intentionLine(row.entry.step.words) + " · " + Self.intentionLine(row.moment)
            if !row.entry.itemWaits.isEmpty { return line }
            return line + " · until " + Self.intentionLine(Self.untilWords(MyQueue.until(row.entry)))
        }
        let heading = "# What I mean to do (mine; I do what's safe now, and raise one only when it's done, it needs someone, or I'm asked)"
        let visible = Set(shown.prefix(6).map(\.entry.item.handle))
        let dueLater = moments.filter { !visible.contains($0.entry.item.handle) && due.contains($0.entry.item.handle) }.count
        let rest = later > 0 ? ["+\(later) more" + (dueLater > 0 ? " (\(dueLater) due now)" : "") + "; queue.list reads them when I need to."] : []
        var queue = lines.isEmpty && rest.isEmpty ? [] : [heading] + lines + rest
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
            focusedAtomIDs: Set(focusedHandles.map { ResidentWorkContext.atomID(handle: $0) }), activeWork: activeWork)
    }

    private static func intentionCondition(_ entry: MyQueue.Entry, at now: Date, person: String, format: DateFormatter)
        -> (words: String, at: Date?) {
        let move = entry.item.nextMove
        guard let condition = move.when else { return (move.condition, nil) }
        switch condition {
        case .every:
            let next = IntentionClock.next(entry.step, after: now)
            return (next.map { format.string(from: $0) } ?? "no next clock moment", next)
        case .at(let date): return (MyQueue.shown(date), date)
        case .afterCard(let card): return ("after card " + card, nil)
        case .userWrites(let door): return ("when \(person) writes" + (door.map { " on " + $0.rawValue } ?? ""), nil)
        case .nextTurn: return ("next turn", nil)
        case .ownTurn: return ("my own turn", nil)
        case .quiet: return ("when it is quiet", nil)
        case .userHere: return ("when \(person) is here", nil)
        case .userAway: return ("when \(person) steps away", nil)
        case .news(let words): return ("on news about " + words, nil)
        case .signal(let name): return ("on " + name, nil)
        }
    }

    private static func wakingSections(_ items: [(item: DeskItem, condition: String?)], in state: DeskState, withPursuit: Bool, cause: Happening?)
        -> [(handle: String, text: String)] {
        guard !items.isEmpty else { return [] }
        let separatorBytes = 2
        var room = ResidentWorkContext.maximumBytes + separatorBytes
        var sections: [(handle: String, lines: [ResidentWorkContext.Line], text: String, minimum: Int)] = []
        for (item, condition) in items {
            guard let lines = waking(item, condition: condition, in: state, withPursuit: withPursuit, cause: cause) else { continue }
            let minimum = ResidentWorkContext.minimumBytes(lines)
            guard minimum + separatorBytes <= room, let text = ResidentWorkContext.fitted(lines) else { continue }
            room -= minimum + separatorBytes
            sections.append((item.handle, lines, text, minimum))
        }
        let byExtraBytes = sections.indices.sorted {
            sections[$0].text.utf8.count - sections[$0].minimum < sections[$1].text.utf8.count - sections[$1].minimum
        }
        var rendered: [Int: String] = [:]
        for (offset, index) in byExtraBytes.enumerated() {
            let section = sections[index]
            let limit = section.minimum + room / (sections.count - offset)
            let text = section.text.utf8.count <= limit ? section.text : ResidentWorkContext.fitted(section.lines, byteLimit: limit)
            guard let text else {
                room += section.minimum + separatorBytes
                continue
            }
            room += section.minimum - text.utf8.count
            rendered[index] = text
        }
        return sections.enumerated().compactMap { index, section in
            rendered[index].map { (section.handle, $0) }
        }
    }

    private static func waking(_ item: DeskItem, condition: String?, in state: DeskState, withPursuit: Bool, cause: Happening?)
        -> [ResidentWorkContext.Line]? {
        let decision: MyQueue.PursuitReturn?
        if withPursuit || item.isPursuit, let cause, MyQueue.isPursuitReturn(cause) {
            guard let current = MyQueue.PursuitReturn(item, in: state.items), current.once == cause.once else { return nil }
            decision = current
        } else { decision = nil }
        guard let truth = ResidentWorkContext.truth(item, in: state, decision: decision == nil ? nil : .review) else { return nil }
        var lines: [ResidentWorkContext.Line] = [("# What woke me: desk." + item.alias, "")]
        if decision == nil, let step = item.step {
            lines.append(("The step: ", NativeContextProjectionText.clean(step.words.trimmedNonEmpty ?? item.title)))
            if let condition { lines.append(("When: ", NativeContextProjectionText.clean(condition))) }
            lines.append(("Until: ", untilWords(MyQueue.Until(step.until))))
            if step.statusIsUnreadable {
                lines.append(("Saved step status unreadable; repair before acting.", ""))
            } else if step.status == .stopped {
                lines.append(("Stopped: ", NativeContextProjectionText.clean(step.reason ?? "no reason was recorded")))
            }
        }
        lines += truth.lines
        if let decision, let pursuit = item.pursuit {
            let ended = decision.lane
            lines.append(("Abandon when: ", NativeContextProjectionText.clean(pursuit.abandonCondition)))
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
            lines.append(("Pursuit done when: ", NativeContextProjectionText.clean(held.doneLooksLike)))
            lines.append(("Pursuit abandon when: ", NativeContextProjectionText.clean(held.abandonCondition)))
        }
        return lines
    }

    private static func untilWords(_ until: MyQueue.Until) -> String {
        switch until {
        case .once: "done once"
        case .standing: "I let it go"
        case .time(let date): MyQueue.shown(date)
        case .words(let words): words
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
