import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MyQueue.swift` | Read the queue, file causal waits and retain Desk result identity |

public enum MyQueue {
    public static let project = "my queue"
    package static let clockOwner = "moment"
    private static let causalMoment = "queue-cause:"
    private static let roomMoment = causalMoment + "room:"

    package static func roomPrefix(_ handle: String) -> String { roomMoment + handle + ":" }

    package static func isRoomLoss(_ happening: Happening?) -> Bool {
        happening?.kind == .moment && happening?.once.hasPrefix(roomMoment) == true
    }

    private static let pursuitMoment = causalMoment + "lane:"

    package static func isCausalMoment(_ happening: Happening?) -> Bool {
        guard let happening else { return false }
        return happening.kind == .moment && happening.once.hasPrefix(causalMoment)
    }

    package static func causalPrefix(_ handle: String, _ wait: DeskStep.CausalWait) -> String {
        let position = wait.since + (wait.sinceRow.map { ":\($0)" } ?? "")
        return causalMoment + handle + ":" + SHA256Hex.of(utf8: position) + ":"
    }

    package static func causalEntry(_ item: DeskItem) -> Entry? {
        guard !item.status.isTerminal, !item.waitsOnParty,
              let step = item.step, step.causalWait != nil, step.canRun,
              carries(item) else { return nil }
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
            guard item.isPursuit, !item.status.isTerminal, !item.isStopped, !item.waitsOnParty, item.status != .blocked,
                  item.step?.causalWait == nil, item.step?.canRun != false, let ending = item.pursuit?.ending,
                  !waitsOnSteps(item, in: items),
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
        if isRoomLoss(happening) {
            guard let entry = DeskRoom.open([item], at: now).first, !item.waitsOnParty, entry.step.canRun,
                  let loss = entry.step.room?.loss, happening.once == roomPrefix(item.handle) + loss else { return nil }
            return entry.step
        }
        if isPursuitReturn(happening) {
            guard let decision = PursuitReturn(item, in: items), happening.once == decision.once else { return nil }
            return decision.authority
        }
        guard let entry = causalEntry(item), let wait = entry.step.causalWait,
              happening.once.hasPrefix(causalPrefix(item.handle, wait)), !isOver(entry, at: now) else { return nil }
        return entry.step
    }

    package static func timeDeclaration(for entry: Entry) -> OneClock.Time? {
        guard let wait = entry.step.causalWait, let date = wait.trigger.time else { return nil }
        let stamp = wait.sources.isEmpty || wait.trigger.choices.count == 1 ? wait.since : wait.since + ":" + DeskClock.nowISO(date)
        return .init(id: clockOwner + ":causal:" + entry.item.handle, next: date, declarationStamp: stamp)
    }

    package static func firedTimeCause(_ entry: Entry, dataRoot: URL) async throws -> String? {
        guard let declaration = timeDeclaration(for: entry),
              try await OneClock.at(dataRoot).hasDeliveredOneShot(declaration) else { return nil }
        return declaration.declarationStamp
    }

    package static func deskResult(_ item: DeskItem) throws -> String {
        if item.status.isTerminal { return deskTerminalResult(item.status.rawValue) }
        var fields = JSONValue.objectOrEmpty(item.toJSON())
        for key in ["updatedAt", "closedAt", "workAttempts", "pursuit", "notify", "cadence", "continuation", "handledThrough", "round"] {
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
            value["filedRow"] = nil
            value["room"] = nil
            return .object(value)
        }
        fields["notes"] = .array(item.notes.map { .object(["author": $0.author.map(JSONValue.string) ?? .null, "text": .string($0.text)]) })
        return try JSONValue.object(fields).serializedSHA256()
    }

    package static func deskTerminalResult(_ status: String) -> String {
        SHA256Hex.of(utf8: "terminal:" + status)
    }

    static func resolvedWait(_ requested: DeskStep.CausalWait, in state: DeskState, stamp: String) throws -> DeskStep.CausalWait {
        var wait = requested
        var all = wait.trigger.choices
        for (index, cause) in all.enumerated() {
            guard case .desk(let key) = cause else { continue }
            guard let target = state.exactItem(key), !target.status.isTerminal else {
                throw ToolFailureError("Name a different open Desk item.", argumentPath: "$.wait_for.desk", effects: .none)
            }
            all[index] = .desk(target.handle)
            if all.count == 1 { wait.baseline = try deskResult(target) }
            else { wait.baselines[target.handle] = try deskResult(target) }
        }
        wait.trigger = all.count == 1 ? all[0] : .first(all)
        if all.count == 1, case .desk = wait.trigger { wait.since = stamp }
        return wait
    }

    static func checkTime(_ wait: DeskStep.CausalWait?) throws {
        if let date = wait?.trigger.time, date <= Date() {
            throw ToolFailureError("That moment has already passed.", argumentPath: "$.wait_for.at", effects: .none)
        }
    }

    package static func setCausalWait(_ requested: DeskStep.CausalWait?, on id: String?, peers: [String],
                                      fileAccess: ICloudChatFileAccessPolicy.Ceiling, turn: String, met: Set<String> = [], store: DeskStore, checking expected: DeskItem?,
                                      edit: DeskStep? = nil)
        async throws -> Filing {
        try await DurableFiles.withFileLock(store.opsPath) {
            let held = try await store.readHeldUnlocked()
            switch try causalWait(requested, on: id, peers: peers, fileAccess: fileAccess, turn: turn, met: met, store: store, held: held,
                                  checking: expected, edit: edit) {
            case .new(let step): return try await store.addQueueStep(step)
            case .kept(let entry): return Filing(entry, .reused, in: held.now, root: store.dataRoot)
            case .change(let item, let ops):
                let written = try await store.commitUnlocked(ops, feed: held.feed)
                guard let saved = written.state.items.first(where: { $0.handle == item.handle }),
                      let savedStep = saved.step else { throw Superseded() }
                return Filing(Entry(item: saved, step: savedStep), .updated, in: written.state, root: store.dataRoot, previous: item.step?.best)
                    .markingChoice(in: store.dataRoot)
            }
        }
    }

    package static func checkCausalWait(_ requested: DeskStep.CausalWait?, on id: String?, fileAccess: ICloudChatFileAccessPolicy.Ceiling,
                                        turn: String, store: DeskStore, checking expected: DeskItem? = nil, edit: DeskStep? = nil) async throws {
        try await DurableFiles.withFileLock(store.opsPath) {
            _ = try causalWait(requested, on: id, peers: [], fileAccess: fileAccess, turn: turn, met: [], store: store,
                               held: try await store.readHeldUnlocked(), checking: expected, edit: edit)
        }
    }

    private enum WaitFiling {
        case new(DeskStep)
        case kept(Entry)
        case change(DeskItem, [DeskOp])
    }

    private static func causalWait(_ requested: DeskStep.CausalWait?, on id: String?, peers: [String],
                                   fileAccess: ICloudChatFileAccessPolicy.Ceiling, turn: String, met: Set<String>, store: DeskStore,
                                   held: DeskHeld.Value, checking expected: DeskItem?, edit: DeskStep?) throws -> WaitFiling {
        let feed = held.feed, state = held.now
        let stamp = DeskClock.commitStamp(notBefore: feed.maxCommittedTs)
        let wait = try requested.map { try resolvedWait($0, in: state, stamp: stamp) }
        let resolved = wait?.trigger
        guard let id else {
            guard var step = edit, let wait else {
                throw ToolFailureError("Give a work step and one wait.", argumentPath: "$.wait_for", effects: .none)
            }
            try checkTime(wait)
            step.causalWait = wait
            return .new(step)
        }
        let target = state.exactItem(id)
        if resolved == nil || edit != nil, target != expected { throw Superseded() }
        guard let item = target, !item.status.isTerminal, carries(item) else {
            throw ToolFailureError("Name an open pursuit, queue step, or Desk item assigned to the agent or to no one, by its exact id.",
                                   argumentPath: "$.id", effects: .none)
        }
        let previous = item.step
        guard previous?.status != .stopped else { throw Superseded() }
        guard resolved == nil || !item.isStopped else {
            throw ToolFailureError("The user stopped this, so nothing it waits for would bring it back. When they say to go on, hand it back "
                + "with desk.wait {handle, on:\"agent\"}; a wait can follow that.", effects: .none, status: .refused)
        }
        var step = edit ?? previous ?? DeskStep(words: item.pursuit?.aim.met ?? "", when: "own_turn", origin: "self", turn: turn)
        if resolved?.targets.contains(item.handle) == true {
            throw ToolFailureError("Name a different live Desk item by its exact id.", argumentPath: "$.wait_for.desk", effects: .none)
        }
        if edit != nil, let previous {
            step.preserveOrigin(of: previous)
            if step.when != previous.when || step.card != previous.card || step.rhythm != previous.rhythm || step.sourceTime != previous.sourceTime {
                if step.status?.isCardRelease == true { step.status = nil }
                step.filedAt = stamp
                step.filedRow = nil
            }
        }
        let answered = resolved != nil && previous?.causalWait.map { met.contains(causalPrefix(item.handle, $0)) } == true
        let unchanged = (resolved == nil || step.declaredWait != nil) && step.waitsFor(wait) && !answered
        let keepWait = unchanged && previous != nil && (resolved == nil || !item.waitsOnParty)
        if keepWait, step == previous { return .kept(Entry(item: item, step: step)) }
        guard resolved != nil || previous != nil else {
            throw ToolFailureError("This item has no declared wait.", argumentPath: "$.wait_for", effects: .none)
        }
        try store.checkHoldsUnlocked([item], in: state)
        if !keepWait {
            try checkTime(wait)
            step.causalWait = wait
            if previous == nil || resolved == nil && step.userRow == nil { step.filedAt = wait?.since ?? stamp }
        }
        step.lifeID = try DataRootLife.current(in: store.dataRoot)
        step.peers = Array(Set(step.peers + peers)).sorted()
        step.fileAccessCeiling = step.fileAccessCeiling.map { $0.intersecting(fileAccess) } ?? fileAccess
        var ops = [DeskOp(handle: item.handle, body: .addRef(ref: DeskRef(kind: .step(step))))]
        if edit != nil, !item.isPursuit {
            let title = step.title(dataRoot: store.dataRoot)
            if title != item.title { ops.append(DeskOp(handle: item.handle, body: .updateTitle(title: title, summary: nil))) }
        }
        if !keepWait, resolved != nil, let kept = feed.reduction.item(item.handle), kept.status == .blocked || kept.waitingOn != nil {
            ops.append(DeskOp(handle: item.handle, body: .setStatus(status: .next, blockedReason: nil, waitingOn: nil,
                progress: item.progress, assignee: item.assignee, laneOf: item.laneOf)))
        }
        for op in ops {
            try DeskStore.validateHierarchyTransition(op, in: state)
            try DeskStore.validatePursuitInvariants(op, in: state, viaGenericPath: false)
        }
        return .change(item, ops)
    }

    package static func isSettled(_ now: DeskItem?, openedOn before: DeskItem) -> Bool {
        guard let now, !now.status.isTerminal else { return true }
        let parked = now.step?.when != before.step?.when || now.step?.causalWait != before.step?.causalWait
            || now.step?.status != before.step?.status || now.deferUntil != before.deferUntil || now.waitingOn != before.waitingOn
            || now.blockedOn != before.blockedOn || now.status == .blocked && before.status != .blocked
        guard parked else { return false }
        if DeskSequencing.isDeferred(now, now: Date()) { return true }
        return now.nextMove != .agent
    }

    public static func carries(_ item: DeskItem) -> Bool {
        !item.status.isTerminal
            && (item.project == project || item.assignee == "agent" || item.assignee?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
    }

    package static func waitsOnSteps(_ item: DeskItem, in items: [DeskItem]) -> Bool {
        item.isPursuit && items.contains { $0.laneOf == item.handle && !$0.status.isTerminal }
    }

    public static func promiseCaptureID(moment: String, candidate: Int) -> String { "promise:" + moment + ":" + String(candidate) }
    public static func promiseCapture(_ id: String, isOf moment: String) -> Bool { id.hasPrefix("promise:" + moment + ":") }

    public struct Entry: Sendable {
        public let item: DeskItem
        public let step: DeskStep
        public var name: String { "desk." + item.alias }
        public var peerBorn: Bool { !(step.peers.isEmpty && step.elevated.isEmpty) }
        public var owedToPerson: Bool { step.owedToPerson }
        public var itemWaits: [String] { itemWaits(dataRoot: nil) }
        func itemWaits(dataRoot: URL?) -> [String] {
            var waits = item.isStopped ? ["stopped by the user until they say to go on"] : []
            if let party = DeskNextMove.party(item, dataRoot: dataRoot) { waits.append(party.condition) }
            if let reason = item.blockedReason, !reason.isEmpty { waits.append("blocked: " + reason) }
            else if waits.isEmpty, item.status == .blocked { waits.append(item.statusDescription) }
            return waits
        }
    }

    public static func entry(_ item: DeskItem) -> Entry? {
        guard carries(item) else { return nil }
        guard let step = item.step, item.project == project || item.isPursuit && step.words.trimmedNonEmpty != nil || !step.promiseCaptures.isEmpty
            else { return nil }
        return Entry(item: item, step: step)
    }

    public static func entries(_ state: DeskState) -> [Entry] {
        state.items.compactMap(entry).sorted { $0.item.updatedAt > $1.item.updatedAt }
    }
}
