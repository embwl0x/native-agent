import NativeAgentCore
import MindCore
import DeskCore
import SenseCore
import Foundation
import NativeAgentShared
// Blueprint: | `SwiftNativeTurnEngine+Intentions.swift` | `SwiftNativeTurnEngine`; Bounded live intentions from their owner |

extension SwiftNativeTurnEngine {
    struct IntentionsContextUnavailable: Error, LocalizedError {
        let underlying: any Error
        let operation: String
        let owner: String
        var errorDescription: String? { underlying.localizedDescription }
    }

    /// What the agent carries, read from its owner for this turn. Trust elevation
    /// does not make a peer's conversation the user's conversation.
    func intentionsContext(now: Date, sessionID: String?, surface: String, turn: Turn, rehearsing: Bool) async throws -> String {
        guard let dataRoot = remPinsDataRoot else { return "" }
        let store = SwiftNativeDeskStore(dataRoot: dataRoot)
        if rehearsing {
            _ = try await store.replayedStateUnlocked(remember: true)
            return ""
        }
        let rawSteering = turn.peerSteering?.checkpointSources ?? []
        let agent = [turn.origin?.agent, turn.envelope?.agent]
            .compactMap { $0 }.first { $0 != "self" }
        let another = agent != nil || !rawSteering.isEmpty || turn.originPrincipal.hasPrefix("agent:")
            || SessionConversation.kind(sessionID, dataRoot: dataRoot)?.isPeerConversation == true
        let peerTurn = turn.untrustedSteering || another && !PeerDataTaint.trustedTurn(turn)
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
        let due: Set<String>
        if let sessionID, turn.execution?.transcriptRowKind == nil {
            due = Set(MyQueueReady.forTurn(items: state.items, session: sessionID, door: surface,
                personTurn: turn.originPrincipal == "person", at: now)
                .filter { $0.itemWaits.isEmpty && turn.envelope?.workIdentity != "carry." + $0.item.handle }.map { $0.item.handle })
        } else {
            due = []
        }
        let entries = MyQueue.entries(state).filter { entry in
            guard entry.step.causalWait == nil else { return false }
            if peerTurn {
                guard let contacts, let origin = entry.step.origin, origin.hasPrefix("agent:") else { return false }
                return peers.contains(PeerTrust.principal(String(origin.dropFirst(6)), dataRoot: turn.dataRoot, peers: contacts))
            }
            return entry.step.origin == "self" || entry.owedToPerson
        }
        // Name-dependent lines are withheld when the profile cannot be read. A missing name uses the literal `"the user"`.
        let waitsOnPerson = entries.contains { entry in
            guard entry.itemWaits.isEmpty else { return false }
            switch MyQueue.when(entry) {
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
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "'next' EEE HH:mm"
        let moments = entries.map { entry -> (entry: MyQueue.Entry, moment: String, at: Date?) in
            if due.contains(entry.item.handle) { return (entry, "due now", nil) }
            let waits = entry.itemWaits
            if !waits.isEmpty { return (entry, waits.joined(separator: "; "), nil) }
            if entry.step.status == "stopped" {
                return (entry, "stopped: " + (entry.step.reason ?? "reconcile before acting"), nil)
            }
            guard let condition = MyQueue.when(entry) else { return (entry, "condition unavailable; repair the saved condition", nil) }
            switch condition {
            case .every:
                let next = IntentionClock.next(entry.step, after: now)
                return (entry, next.map { format.string(from: $0) } ?? "no next clock moment", next)
            case .at(let date): return (entry, MyQueue.shown(date), date)
            case .afterCard(let card): return (entry, "after card " + card, nil)
            case .userWrites(let door): return (entry, "when \(person) writes" + (door.map { " on " + $0.rawValue } ?? ""), nil)
            case .nextTurn: return (entry, "next turn", nil)
            case .ownTurn: return (entry, "my own turn", nil)
            case .quiet: return (entry, "when it is quiet", nil)
            case .userHere: return (entry, "when \(person) is here", nil)
            case .userAway: return (entry, "when \(person) steps away", nil)
            case .news(let words): return (entry, "on news about " + words, nil)
            case .signal(let name): return (entry, "on " + name, nil)
            }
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
        // A user's turn carries only the steps due on it: handed the whole list every turn, the agent recited it to the user. The rest ride the agent's own
        // turns.
        let personTurn = !peerTurn && turn.originPrincipal == "person"
        let shown = personTurn ? moments.filter { due.contains($0.entry.item.handle) } : moments
        let later = moments.count - min(shown.count, 6)
        let lines = shown.prefix(6).map { row in
            if due.contains(row.entry.item.handle) {
                let line = MyQueueReady.line(row.entry.item, at: now, dataRoot: dataRoot)
                return "- " + row.entry.name + " · due now · " + line.head + " " + line.rest
            }
            let line = "- " + row.entry.name + " · " + Self.intentionLine(row.entry.step.words) + " · " + Self.intentionLine(row.moment)
            if !row.entry.itemWaits.isEmpty { return line }
            let until: String
            switch MyQueue.until(row.entry) {
            case .once: until = "done once"
            case .standing: until = "I let it go"
            case .time(let date): until = MyQueue.shown(date)
            case .words(let words): until = words
            }
            return line + " · until " + Self.intentionLine(until)
        }
        let heading = "# What I mean to do (mine; I do what's safe now, and raise one only when it's done, it needs someone, or I'm asked)"
        let visible = Set(shown.prefix(6).map(\.entry.item.handle))
        let dueLater = moments.filter { !visible.contains($0.entry.item.handle) && due.contains($0.entry.item.handle) }.count
        let rest = later > 0 ? ["+\(later) more" + (dueLater > 0 ? " (\(dueLater) due now)" : "") + "; queue.list reads them when I need to."] : []
        return lines.isEmpty && rest.isEmpty ? "" : ([heading] + lines + rest).joined(separator: "\n")
    }

    private static func personName(dataRoot: URL) throws -> String {
        try MemoryRecallQueryExpansion.names(storeDirectory: dataRoot.appendingPathComponent("memory", isDirectory: true)).user ?? "the user"
    }

    private static func intentionLine(_ words: String) -> String {
        let line = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 140 ? String(line.prefix(139)) + "…" : line
    }
}
