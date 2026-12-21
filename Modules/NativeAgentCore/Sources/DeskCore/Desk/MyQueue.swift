import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MyQueue.swift` | Read the queue and retain causal and Desk result identity |

public enum MyQueue {
    public static let project = "my queue"
    package static let clockOwner = "moment"
    private static let causalMoment = "queue-cause:"
    private static let pursuitMoment = causalMoment + "lane:"

    package static func isCausalMoment(_ happening: Happening?) -> Bool {
        guard let happening else { return false }
        return happening.kind == .moment && happening.once.hasPrefix(causalMoment)
    }

    package static func causalPrefix(_ handle: String, _ wait: DeskStep.CausalWait) -> String {
        causalMoment + handle + ":" + SHA256Hex.of(utf8: wait.since) + ":"
    }

    package static func causalEntry(_ item: DeskItem) -> Entry? {
        guard !item.status.isTerminal, !item.waitsOnParty,
              let step = item.step, step.causalWait != nil, step.canRun,
              item.isPursuit || carries(item) else { return nil }
        return Entry(item: item, step: step)
    }

    package struct PursuitReturn: Sendable {
        package let lane: DeskItem
        package let occurrence: Date
        package let prefix: String
        package let once: String
        package let outcome: String?
        package let authority: DeskStep
        package let closingSources: [String]?
        package let opID: String

        package init?(_ item: DeskItem, in items: [DeskItem]) {
            guard item.isPursuit, !item.status.isTerminal, !item.waitsOnParty, item.status != .blocked,
                  item.step?.causalWait == nil, item.step?.canRun != false, let ending = item.pursuit?.ending,
                  !items.contains(where: { $0.laneOf == item.handle && !$0.status.isTerminal }),
                  let ended = items.first(where: { $0.handle == ending.handle && $0.laneOf == item.handle }),
                  ended.status.isTerminal, let closed = ended.closedAt.flatMap(DeskClock.parseISO) else { return nil }
            lane = ended
            occurrence = closed
            outcome = ending.outcome
            closingSources = ending.sources
            opID = ending.opID
            prefix = pursuitMoment + item.handle + ":" + ended.handle + ":"
            once = prefix + SHA256Hex.of(utf8: ending.opID)
            var step = item.step ?? DeskStep(words: "", when: "own_turn", origin: "self")
            if let previous = ended.step {
                step.peers += previous.peers + previous.elevated
                if let ceiling = previous.fileAccessCeiling {
                    step.fileAccessCeiling = step.fileAccessCeiling.map { $0.intersecting(ceiling) } ?? ceiling
                }
            }
            authority = step
        }

        package func pending(dataRoot: URL) throws -> Bool {
            try ExperienceStore.at(dataRoot).recordedExperience(Happening.id(once: once))?.isOpen != false
        }
    }

    package static func isPursuitReturn(_ happening: Happening) -> Bool {
        happening.kind == .moment && happening.once.hasPrefix(pursuitMoment)
    }

    package static func causalStep(_ item: DeskItem, in items: [DeskItem], for happening: Happening, at now: Date) -> DeskStep? {
        if isPursuitReturn(happening) {
            guard let decision = PursuitReturn(item, in: items), happening.once == decision.once else { return nil }
            return decision.authority
        }
        guard let entry = causalEntry(item), let wait = entry.step.causalWait,
              happening.once.hasPrefix(causalPrefix(item.handle, wait)), !isOver(entry, at: now) else { return nil }
        return entry.step
    }

    package static func timeDeclaration(for entry: Entry) -> OneClock.Time? {
        guard let wait = entry.step.causalWait, case .at(let date) = wait.trigger else { return nil }
        return .init(id: clockOwner + ":causal:" + entry.item.handle, next: date, declarationStamp: wait.since)
    }

    package static func firedTimeCause(_ entry: Entry, dataRoot: URL) async throws -> String? {
        guard let declaration = timeDeclaration(for: entry),
              try await OneClock.at(dataRoot).hasDeliveredOneShot(declaration) else { return nil }
        return declaration.declarationStamp
    }

    package static func deskResult(_ item: DeskItem) throws -> String {
        if item.status.isTerminal { return deskTerminalResult(item.status.rawValue) }
        var fields = JSONValue.objectOrEmpty(item.toJSON())
        for key in ["updatedAt", "closedAt", "workAttempts", "pursuit", "notify", "cadence", "continuation"] {
            fields[key] = nil
        }
        fields["refs"] = .array(item.refs.compactMap { ref in
            if case .step = ref.kind { return nil }
            var value = JSONValue.objectOrEmpty(ref.toJSON())
            value["refId"] = nil
            return .object(value)
        })
        fields["step"] = item.step.map { step in
            var value = step.fields
            value["filedAt"] = nil
            return .object(value)
        }
        fields["notes"] = .array(item.notes.map { .object(["author": $0.author.map(JSONValue.string) ?? .null, "text": .string($0.text)]) })
        return try JSONValue.object(fields).serializedSHA256()
    }

    package static func deskTerminalResult(_ status: String) -> String {
        SHA256Hex.of(utf8: "terminal:" + status)
    }

    package static func setCausalWait(_ trigger: DeskStep.CausalWait.Trigger?, on id: String, peers: [String],
                                      fileAccess: ICloudChatFileAccessPolicy.Ceiling, store: DeskStore, checking expected: DeskItem?)
        async throws -> (Entry, Change) {
        try await DurableFiles.withFileLock(store.opsPath) {
            let feed = try await store.readFeedUnlocked()
            let state = try store.inCurrentLife(DeskStore.compact(base: feed.base, feed.ops))
            func named(_ id: String) -> DeskItem? {
                let alias = DeskState.exactNumber(id)
                return state.items.first { $0.handle == id || $0.alias == alias }
            }
            if trigger == nil, named(id) != expected { throw Superseded() }
            guard let item = named(id), !item.status.isTerminal, item.isPursuit || carries(item) else {
                throw ToolFailureError("Name an open pursuit, queue step, or Desk item assigned to the agent or to no one, by its exact id.",
                                       argumentPath: "$.id", effects: .none)
            }
            let previous = item.step
            guard previous?.status != .stopped else { throw Superseded() }
            var step = previous ?? DeskStep(words: item.pursuit?.doneLooksLike ?? "", when: "own_turn", origin: "self")
            var resolved = trigger
            var baseline: String?
            switch trigger {
            case .desk(let key)?:
                guard let target = named(key), target.handle != item.handle else {
                    throw ToolFailureError("Name a different live Desk item by its exact id.", argumentPath: "$.wait_for.desk", effects: .none)
                }
                resolved = .desk(target.handle)
                baseline = try deskResult(target)
            default: break
            }
            if resolved != nil {
                guard step.action == nil, step.say == nil, step.rhythm == nil else {
                    throw ToolFailureError("Use a carried work step without a habit, fixed speech or repeating rhythm.", argumentPath: "$.wait_for", effects: .none)
                }
            }
            if step.causalWait?.trigger == resolved, previous != nil, resolved == nil || !item.waitsOnParty {
                return (Entry(item: item, step: step), .reused)
            }
            guard trigger != nil || previous != nil else {
                throw ToolFailureError("This item has no declared wait.", argumentPath: "$.wait_for", effects: .none)
            }
            if case .at(let date)? = resolved, date <= Date() {
                throw ToolFailureError("Declare a future ISO 8601 instant.", argumentPath: "$.wait_for.at", effects: .none)
            }
            if let conflict = try await store.runHold(item.handle) { throw conflict }
            let stamp = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
            step.causalWait = resolved.map { DeskStep.CausalWait(trigger: $0, since: stamp, baseline: baseline) }
            if previous == nil || resolved == nil { step.filedAt = stamp }
            step.lifeID = try DataRootLife.current(in: store.dataRoot)
            step.peers = Array(Set(step.peers + peers)).sorted()
            step.fileAccessCeiling = step.fileAccessCeiling.map { $0.intersecting(fileAccess) } ?? fileAccess
            var ops = [DeskOp(handle: item.handle, body: .addRef(ref: DeskRef(kind: .step(step))))]
            if resolved != nil, item.status == .blocked || item.waitingOn != nil {
                ops.append(DeskOp(handle: item.handle, body: .setStatus(status: .next, blockedReason: nil, waitingOn: nil,
                    progress: item.progress, assignee: item.assignee, laneOf: item.laneOf)))
            }
            for op in ops {
                try DeskStore.validateHierarchyTransition(op, in: state)
                try DeskStore.validatePursuitInvariants(op, in: state, viaGenericPath: false)
            }
            let written = try await store.commitUnlocked(ops, feed: feed)
            guard let saved = written.state.items.first(where: { $0.handle == item.handle }),
                  let savedStep = saved.step else { throw Superseded() }
            return (Entry(item: saved, step: savedStep), .updated)
        }
    }

    public static func carries(_ item: DeskItem) -> Bool {
        !item.isPursuit && !item.status.isTerminal
            && (item.project == project || item.assignee == "agent" || item.assignee?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
    }

    public static func promiseCaptureID(moment: String, candidate: Int) -> String { "promise:" + moment + ":" + String(candidate) }

    public struct Entry: Sendable {
        public let item: DeskItem
        public let step: DeskStep
        public var name: String { "desk." + item.alias }
        public var peerBorn: Bool { !(step.peers.isEmpty && step.elevated.isEmpty) }
        public var owedToPerson: Bool { step.owedToPerson }
        public var itemWaits: [String] { itemWaits(dataRoot: nil) }
        func itemWaits(dataRoot: URL?) -> [String] {
            var waits: [String] = []
            if let party = DeskNextMove.party(item, dataRoot: dataRoot) { waits.append(party.condition) }
            if let reason = item.blockedReason, !reason.isEmpty { waits.append("blocked: " + reason) }
            else if waits.isEmpty, item.status == .blocked { waits.append(item.statusDescription) }
            return waits
        }
    }

    public static func entry(_ item: DeskItem) -> Entry? {
        guard carries(item) else { return nil }
        guard let step = item.step, item.project == project || !step.promiseCaptures.isEmpty else { return nil }
        return Entry(item: item, step: step)
    }

    public static func entries(_ state: DeskState) -> [Entry] {
        state.items.compactMap(entry).sorted { $0.item.updatedAt > $1.item.updatedAt }
    }

    public static func readout(_ entry: Entry, in state: DeskState, plan: DeskSequencing.ItemPlan?, next: Date? = nil,
                               at now: Date = Date(), dataRoot: URL? = nil) -> JSONValue {
        let move = DeskNextMove(entry.item, plan: plan, dataRoot: dataRoot, at: now)
        func clip(_ text: String) -> String { text.count > 200 ? String(text.prefix(199)) + "…" : text }
        var waits: [String] = []
        if let plan {
            waits = plan.effectiveBlockers.map { handle in
                state.items.first(where: { $0.handle == handle }).map { "desk." + $0.alias } ?? handle
            }
            if plan.isDeferred, let deferUntil = entry.item.deferUntil { waits.append("deferred until " + deferUntil) }
            if plan.blockedByCycle { waits.append("dependency cycle; repair the named dependencies") }
            if let parent = plan.heldBy {
                waits.append("held by " + (state.items.first(where: { $0.handle == parent }).map { "desk." + $0.alias } ?? parent)
                    + " above it until that can move")
            }
        } else {
            waits.append("Desk dependency readiness unavailable")
        }
        waits += entry.itemWaits(dataRoot: dataRoot).filter { $0 != move.condition }
        if entry.step.status == .stopped { waits.append("stopped; reconcile before acting") }
        if entry.step.statusIsUnreadable { waits.append("saved step status unreadable; repair before acting") }
        if move == .event(.unavailable) { waits.append("condition unavailable; repair " + entry.step.when) }
        let shown = waits.prefix(5).map(clip) + (waits.count > 5 ? ["+\(waits.count - 5) more; desk.read {handle} lists them"] : [])
        var fields: [String: JSONValue] = [
            "name": .string(entry.name), "words": .string(entry.step.words),
            "filed_at": .string(entry.step.filedAt ?? entry.item.openedAt),
            "next_move": .string(move.who), "when": .string(clip(move.condition)), "waits_on": .array(shown.map(JSONValue.string)),
        ]
        if let report = entry.step.report { fields["report"] = .string(report) }
        if case .event(.cause(let trigger)) = move { fields["wait_for"] = trigger.json }
        if let back = move.comesBack(entry, next: next, at: now) { fields["comes_back"] = .string(clip(back)) }
        switch until(entry) {
        case .time(let ends): fields["ends"] = .string(Self.shown(ends))
        case .words(let done): fields["ends"] = .string(clip("when " + done))
        case .once, .standing: break
        }
        return .object(fields)
    }
}
