import NativeAgentShared
import SenseCore
import Foundation
import PersistenceCore
// Blueprint: | `DeskItem.swift` | Derived work and explicit progress; statusDescription shares persisted wait truth |


public struct DeskProgress: Sendable, Equatable {
    public let done: Int
    public let total: Int
    public let note: String?

    public init?(done: Int, total: Int, note: String? = nil) {
        guard done >= 0, total > 0, done <= total else { return nil }
        self.done = done
        self.total = total
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = trimmed?.isEmpty == false ? trimmed : nil
    }

    public func toJSON() -> JSONValue {
        var object: [String: JSONValue] = [
            "done": .int(Int64(done)),
            "total": .int(Int64(total)),
        ]
        if let note { object["note"] = .string(note) }
        return .object(object)
    }

    public static func fromJSON(_ value: JSONValue) -> DeskProgress? {
        guard case .object(let object) = value,
              let done = jsonInt(object, "done"),
              let total = jsonInt(object, "total") else { return nil }
        return DeskProgress(done: done, total: total, note: object["note"]?.stringValue)
    }
}

public struct DeskItem: Sendable, Equatable {
    public static let tasksProject = "Tasks"
    public static let tasksKind = DeskKind.project
    public static let workshopProject = "workshop"
    public var statusDescription: String {
        if !status.isTerminal, let party = waitingOn?.trimmingCharacters(in: .whitespacesAndNewlines), !party.isEmpty {
            return "waiting on " + party
        }
        return status.rawValue
    }
    public var stateWords: String { statusDescription.hasPrefix("waiting on ") ? statusDescription : spokenStatus }
    public var spokenStatus: String {
        if status == .now { return "in progress" }
        if status == .watch, kind != .watch { return "queued" }
        return status.displayLabel
    }
    public var continuation: DeskContinuation?
    public var findingKey: String?
    public var handle: String
    public var alias: String
    public var parent: String?
    public var kind: DeskKind
    public var status: DeskStatus
    public var project: String
    public var title: String
    public var summary: String?
    public var assignee: String?
    public var laneOf: String?
    public var progress: DeskProgress?
    public var refs: [DeskRef]
    public var step: DeskStep? {
        refs.reversed().lazy.compactMap { ref -> DeskStep? in
            guard case .step(var step) = ref.kind else { return nil }
            if step.filedAt == nil, step.userRow != nil { step.filedAt = openedAt }
            if step.peers.isEmpty, step.elevated.isEmpty, let origin = step.origin, origin.hasPrefix("agent:"),
               step.causalWait?.trigger.rows.contains(where: { $0.who == DeskWaitRow.user || $0.hearsWords }) == true {
                step.peers = [String(origin.dropFirst(6))]
            }
            return step
        }.first
    }
    public func displayTitle(dataRoot: URL, peerName: (String) -> String?) -> String {
        guard let step, title == step.withheldTitle || title == step.ownTitle else { return title }
        guard step.title(dataRoot: dataRoot) == step.withheldTitle else { return step.ownTitle }
        let named = (step.peers + step.elevated).compactMap(peerName)
        return named.isEmpty ? title : "A step from \(named.joined(separator: ", "))'s turn"
    }
    public var plainTitle: String { step.map { title == $0.withheldTitle } == true ? "A step from another agent's turn" : title }
    public var cadence: Cadence
    public var notify: NotifyPolicy
    public var notes: [DeskNote]
    public var openedAt: String
    public var updatedAt: String
    public var closedAt: String?
    public var pinned: Bool
    public var blockedReason: String?
    public var waitingOn: String?
    public var blockedOn: [String]
    public var deferUntil: String?
    public var origin: DeskOrigin
    public var pursuit: Pursuit?
    public var workAttempts: [DeskWorkAttempt]
    package var handledThrough: String?
    package var round: DeskRound?
    public var aim: DeskAim? { step?.aim ?? pursuit?.aim }
    package var workSession: String { Self.workPrefix + handle }
    package static let workPrefix = "work-"
    package var waitsForChange: Bool {
        guard round?.quietTurn != nil, let handled = handledThrough.flatMap(DeskClock.parseISO),
              let updated = DeskClock.parseISO(updatedAt), updated <= handled else { return false }
        if let step {
            guard step.action == nil, step.say == nil, step.causalWait == nil else { return false }
            switch MyQueue.When(step.when, card: step.card) {
            case .ownTurn?: break
            case .at(let date)? where date <= handled: break
            default: return false
            }
        }
        return true
    }
    package var goesOn: Bool { takesRounds && [.made, .looked].contains(round?.outcome) }
    package var opensLook: Bool { takesRounds && round?.outcome == .made }
    package var takesRounds: Bool {
        aim != nil && step.map { $0.action == nil && $0.say == nil && $0.rhythm == nil } != false
    }
    package var isStopped: Bool { takesRounds && round?.outcome == .stopped }
    package var opensRound: Bool { goesOn || takesRounds && round?.outcome == .resumed }
    package func stands(as seen: DeskItem) -> Bool { updatedAt == seen.updatedAt && round == seen.round }
    func handsBack(directed: Date?) -> Bool {
        guard isStopped else { return rests }
        guard let directed else { return false }
        return round.flatMap { DeskClock.parseISO($0.at) }.map { directed > $0 } ?? true
    }
    func hasHeard(_ words: DeskStep, saidIn turn: String?) -> Bool {
        guard let turn, let step, step.turn == turn, let handledThrough, handledThrough >= updatedAt else { return false }
        return words.when == step.when && words.sourceTime == step.sourceTime && words.card == step.card && words.aim == step.aim
            && words.prove == step.prove && words.proofOf == step.proofOf && words.declaredWait == step.declaredWait
    }
    var rests: Bool { takesRounds && [.nothing, .stopped].contains(round?.outcome) }
    var handBack: DeskOpBody { .markHandled(through: handledThrough ?? openedAt, round: DeskRound(.resumed)) }
    func aimQuestion(in dataRoot: URL) -> String? {
        guard let aim else { return nil }
        let chosen = (try? step?.best?.standing(in: dataRoot))?.words ?? step?.best.map { "The best version is " + $0.words }
        let shown = (chosen ?? round?.newest.map { "The newest is " + $0 }).map { $0 + ". " } ?? ""
        guard let why = round?.behind else {
            return Self.notThere(aim) + "My last round changed nothing. " + shown + "Is it good as it is, or what should I do differently?"
        }
        return Self.notThere(aim) + why + (why.last.map { ".!?".contains($0) } == true ? " " : ". ") + shown + "Tell me when to go on."
    }

    package var asksAboutAim: Bool { status == .blocked && aim.map { blockedReason?.hasPrefix(Self.notThere($0)) == true } == true }
    private static func notThere(_ aim: DeskAim) -> String { "This is not there yet: \(aim.met). " }

    package var isOwnWork: Bool { step?.ownWork ?? isPursuit }
    public var isPursuit: Bool { origin == .agent && kind == .project && pursuit != nil }

    package var nextMove: DeskNextMove { DeskNextMove(self) }
    package var waitsOnParty: Bool { DeskNextMove.party(self) != nil }
    public var requiresOwnerInput: Bool { OwnerAttentionPolicy.waitsOnOwner(self) }

    package func changedForWatch(since old: DeskItem) -> Bool {
        if round?.outcome != old.round?.outcome || nextMove != old.nextMove { return true }
        guard updatedAt != old.updatedAt else { return false }
        var prior = old, fresh = self
        fresh.updatedAt = old.updatedAt
        fresh.handledThrough = old.handledThrough
        fresh.round = old.round
        fresh.notify.lastNotifiedAt = old.notify.lastNotifiedAt
        fresh.workAttempts = old.workAttempts
        if let previous = old.step, let step, previous.room != step.room, previous.sameFiling(as: step),
           let index = fresh.refs.lastIndex(where: { $0.kind.token == "step" }) {
            fresh.refs[index].kind = .step(previous)
        }
        fresh.notes.removeAll { $0.releaseCondition != nil || $0.carriedOccurrence != nil }
        prior.notes.removeAll { $0.releaseCondition != nil || $0.carriedOccurrence != nil }
        prior.notes = Array(prior.notes.suffix(fresh.notes.count))
        return fresh != prior
    }

    public init(
        handle: String,
        alias: String,
        parent: String? = nil,
        kind: DeskKind,
        status: DeskStatus = .watch,
        project: String,
        title: String,
        summary: String? = nil,
        assignee: String? = nil,
        laneOf: String? = nil,
        progress: DeskProgress? = nil,
        refs: [DeskRef] = [],
        cadence: Cadence = Cadence(),
        notify: NotifyPolicy = NotifyPolicy(),
        notes: [DeskNote] = [],
        openedAt: String,
        updatedAt: String,
        closedAt: String? = nil,
        pinned: Bool = false,
        blockedReason: String? = nil,
        waitingOn: String? = nil,
        origin: DeskOrigin = .owner,
        pursuit: Pursuit? = nil,
        blockedOn: [String] = [],
        deferUntil: String? = nil,
        workAttempts: [DeskWorkAttempt] = [],
        continuation: DeskContinuation? = nil,
        findingKey: String? = nil
    ) {
        self.handle = handle
        self.continuation = continuation
        self.findingKey = findingKey
        self.alias = alias
        self.parent = parent
        self.kind = kind
        self.status = status
        self.project = project
        self.title = title
        self.summary = summary
        self.assignee = assignee
        self.laneOf = laneOf
        self.progress = progress
        self.refs = refs
        self.cadence = cadence
        self.notify = notify
        self.notes = notes
        self.openedAt = openedAt
        self.updatedAt = updatedAt
        self.closedAt = closedAt
        self.pinned = pinned
        self.blockedReason = blockedReason
        self.waitingOn = waitingOn
        self.origin = origin
        self.pursuit = pursuit
        self.blockedOn = blockedOn
        self.deferUntil = deferUntil
        self.workAttempts = workAttempts
    }

    package var currentRefs: [DeskRef] {
        let newestStep = refs.lastIndex { $0.kind.token == "step" }
        return refs.indices.filter { refs[$0].kind.token != "step" || $0 == newestStep }.map { refs[$0] }
    }

    public func toJSON() -> JSONValue {
        var obj: [String: JSONValue] = [
            "handle": .string(handle),
            "alias": .string(alias),
            "kind": .string(kind.rawValue),
            "status": .string(status.rawValue),
            "project": .string(project),
            "title": .string(title),
            "cadence": cadence.toJSON(),
            "notify": notify.toJSON(),
            "openedAt": .string(openedAt),
            "updatedAt": .string(updatedAt),
            "pinned": .bool(pinned),
        ]
        if let parent, !parent.isEmpty { obj["parent"] = .string(parent) }
        if let summary, !summary.isEmpty { obj["summary"] = .string(summary) }
        if let assignee, !assignee.isEmpty { obj["assignee"] = .string(assignee) }
        if let laneOf, !laneOf.isEmpty { obj["laneOf"] = .string(laneOf) }
        if let progress { obj["progress"] = progress.toJSON() }
        if !refs.isEmpty { obj["refs"] = .array(refs.map { $0.toJSON() }) }
        if !notes.isEmpty { obj["notes"] = .array(notes.map { $0.toJSON() }) }
        if let closedAt, !closedAt.isEmpty { obj["closedAt"] = .string(closedAt) }
        if let blockedReason, !blockedReason.isEmpty { obj["blockedReason"] = .string(blockedReason) }
        if let waitingOn, !waitingOn.isEmpty { obj["waitingOn"] = .string(waitingOn) }
        if !blockedOn.isEmpty { obj["blockedOn"] = .array(blockedOn.map { .string($0) }) }
        if let deferUntil, !deferUntil.isEmpty { obj["deferUntil"] = .string(deferUntil) }
        if origin != .owner { obj["origin"] = .string(origin.rawValue) }
        if let pursuit { obj["pursuit"] = pursuit.toJSON() }
        if !workAttempts.isEmpty { obj["workAttempts"] = .array(workAttempts.map { $0.toJSON() }) }
        if let continuation { obj["continuation"] = continuation.toJSON() }
        if let findingKey { obj["findingKey"] = .string(findingKey) }
        if let handledThrough { obj["handledThrough"] = .string(handledThrough) }
        if let round { obj["round"] = round.json }
        return .object(obj)
    }

    public static func fromJSON(_ value: JSONValue) -> DeskItem? {
        guard case .object(let obj) = value,
              let handle = obj["handle"]?.stringValue,
              let alias = obj["alias"]?.stringValue,
              let kindRaw = obj["kind"]?.stringValue, let kind = DeskKind(rawValue: kindRaw),
              let statusRaw = obj["status"]?.stringValue, let status = DeskStatus(rawValue: statusRaw),
              let project = obj["project"]?.stringValue,
              let title = obj["title"]?.stringValue,
              let openedAt = obj["openedAt"]?.stringValue,
              let updatedAt = obj["updatedAt"]?.stringValue,
              case .bool(let pinned)? = obj["pinned"],
              let cadenceValue = obj["cadence"], let cadence = Cadence.fromJSON(cadenceValue),
              let notifyValue = obj["notify"], let notify = NotifyPolicy.fromJSON(notifyValue),
              DeskJSON.optionalStringsAreValid(obj, keys: ["parent", "summary", "assignee", "laneOf", "closedAt", "blockedReason", "waitingOn", "origin",
                  "deferUntil", "findingKey", "handledThrough"]),
              let refs = deskStoredCollection(obj["refs"], decode: DeskRef.fromJSON),
              let notes = deskStoredCollection(obj["notes"], decode: DeskNote.fromJSON),
              let blockedOn = DeskJSON.strings(obj["blockedOn"]) else { return nil }
        guard let workAttempts = DeskWorkAttempt.readAttempts(obj) else { return nil }
        let pursuit = obj["pursuit"].flatMap(Pursuit.fromJSON)
        if obj["pursuit"] != nil && pursuit == nil { return nil }
        if let pursuit,
           pursuit.retiredSessions.addingReportingOverflow(workAttempts.count).overflow { return nil }
        let continuation = obj["continuation"].flatMap(DeskContinuation.fromJSON)
        if obj["continuation"] != nil && continuation == nil { return nil }
        let progress = obj["progress"].flatMap(DeskProgress.fromJSON)
        if obj["progress"] != nil && progress == nil { return nil }
        let origin: DeskOrigin
        if let raw = obj["origin"]?.stringValue {
            guard let decoded = DeskOrigin(rawValue: raw) else { return nil }
            origin = decoded
        } else { origin = .owner }
        if let until = obj["deferUntil"]?.stringValue, DeskSequencing.parseDeferStamp(until) == nil { return nil }
        var item = DeskItem(
            handle: handle, alias: alias, parent: obj["parent"]?.stringValue,
            kind: kind, status: status, project: project, title: title,
            summary: obj["summary"]?.stringValue,
            assignee: obj["assignee"]?.stringValue,
            laneOf: obj["laneOf"]?.stringValue,
            progress: progress,
            refs: refs,
            cadence: cadence,
            notify: notify,
            notes: notes, openedAt: openedAt, updatedAt: updatedAt,
            closedAt: obj["closedAt"]?.stringValue,
            pinned: pinned,
            blockedReason: obj["blockedReason"]?.stringValue,
            waitingOn: obj["waitingOn"]?.stringValue,
            origin: origin,
            pursuit: pursuit,
            blockedOn: blockedOn,
            deferUntil: obj["deferUntil"]?.stringValue,
            workAttempts: workAttempts,
            continuation: continuation,
            findingKey: obj["findingKey"]?.stringValue
        )
        item.handledThrough = obj["handledThrough"]?.stringValue
        item.round = obj["round"].flatMap(DeskRound.init)
        if obj["round"] != nil, item.round == nil { return nil }
        return item
    }
}
