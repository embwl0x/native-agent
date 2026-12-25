import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `DeskStep.swift` | A step's words, moment, aim and the version chosen for it, with a promise's quoted evidence, origin, watch reporting, occurrence and stored identity kept distinct, and whether it still says what was first asked |

public struct DeskStep: Sendable, Equatable {
    public var lifeID: String?
    public var status: Status?
    public var reason: String?
    public var words: String
    public var when: String
    package var sourceTime: SourceTime?
    public var rhythm: JSONValue?
    public var clockStart: String?
    public var scheduledJobID: String?
    public var until: String?
    public var aim: DeskAim?
    package var best: DeskChoice?
    public var say: String?
    package var sayRequested: Bool?
    package var actionRequested: Bool?
    package var requestedWords: Bool { sayRequested ?? owedToPerson }
    public var quietReport = false
    public var card: String?
    public var action: JSONValue?
    public private(set) var habitRevision: String?
    struct Evidence: Sendable, Equatable {
        let quote: String?
        let session: String?
        let turn: String?
    }
    var evidence: Evidence
    public var source: String? { evidence.quote }
    public var turn: String? { evidence.turn }
    package var heardIn: (session: String, turn: String)? {
        guard source != nil, let session = evidence.session, !session.isEmpty, let turn, !turn.isEmpty else { return nil }
        return (session, turn)
    }
    public var promiseCaptures: [String]
    public var prove: Bool
    package var proofOf: [DeskThing] = []
    package var hasProofSubject: Bool {
        !proofOf.isEmpty && proofOf.allSatisfy { $0.promised && !$0.name.contains("[REDACTED_") }
    }
    public var peers: [String]
    public var elevated: [String]
    public var fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling?
    public var session: String?
    package var run: String?
    public var origin: String?
    package var ownWork: Bool?
    public var filedAt: String?
    public var replyRoute: JSONValue?
    package var causalWait: CausalWait?
    public private(set) var asFirstAsked: Bool? = true

    public enum Status: Sendable, Equatable {
        case stopped
        case cardReleased(String)
        case legacyCardReleased
        case unreadable(String)

        private static let releasePrefix = "card_released:"

        fileprivate init?(_ value: JSONValue, condition: MyQueue.When) {
            guard let text = value.stringValue else { return nil }
            switch (text, condition) {
            case ("stopped", _): self = .stopped
            case ("card_released", .afterCard): self = .legacyCardReleased
            case (_, .afterCard(let card)) where text == Self.releasePrefix + card: self = .cardReleased(card)
            default: self = .unreadable(text)
            }
        }

        fileprivate var stored: String {
            switch self {
            case .stopped: "stopped"
            case .cardReleased(let card): Self.releasePrefix + card
            case .legacyCardReleased: "card_released"
            case .unreadable(let text): text
            }
        }

        var isCardRelease: Bool {
            switch self {
            case .cardReleased, .legacyCardReleased: true
            case .stopped, .unreadable: false
            }
        }
    }

    package var statusIsUnreadable: Bool { if case .unreadable? = status { true } else { false } }
    package var canRun: Bool {
        switch status {
        case nil, .cardReleased?, .legacyCardReleased?: true
        case .stopped?, .unreadable?: false
        }
    }

    package struct CausalWait: Sendable, Equatable {
        package enum Trigger: Sendable, Equatable {
            case at(Date)
            case happening(Happening.Kind, subject: String)
            case desk(String)
            case row(DeskWaitRow)

            package init?(_ value: JSONValue) {
                guard let fields = value.objectValue, fields.count == 1 else { return nil }
                if let at = fields["at"]?.stringValue, let date = DeskClock.parseISO(at) {
                    self = .at(date)
                } else if let signal = fields["happening"]?.objectValue, signal.count == 2,
                          let name = signal["kind"]?.stringValue, let kind = Happening.Kind(rawValue: name),
                          let subject = Self.address(signal["subject"]) {
                    self = .happening(kind, subject: subject)
                } else if let handle = Self.address(fields["desk"]) {
                    self = .desk(handle)
                } else if let row = DeskWaitRow(fields["row"]) {
                    self = .row(row)
                } else { return nil }
            }

            package static let forms = "{at:ISO}, {minutes:N} from now, " + SourceTime.form + ", {happening:{kind,subject}}, {desk:id}, " + DeskWaitRow.forms

            package static func misfit(_ value: JSONValue) -> DeskWaitRow.Misfit? {
                guard let fields = value.objectValue, fields.count == 1, let given = fields["row"],
                      case .failure(let misfit) = DeskWaitRow.read(given) else { return nil }
                return .init(field: "row." + misfit.field, takes: misfit.takes)
            }

            package init?(declared value: JSONValue) {
                var value = value
                if let fields = value.objectValue, fields.count == 1, let minutes = fields["minutes"]?.integerValue, minutes > 0, minutes <= 5_256_000 {
                    self = .at(Date(timeIntervalSinceNow: Double(minutes) * 60))
                    return
                }
                if case .object(var fields) = value, let at = fields["at"]?.stringValue,
                   let day = NativeTimestampFormat.dateWordWindow(at) {
                    fields["at"] = .string(NativeTimestampFormat.plainZulu(day.start))
                    value = .object(fields)
                }
                self.init(value)
            }

            private static func address(_ value: JSONValue?) -> String? {
                guard let text = value?.stringValue, !text.isEmpty, text.count <= 4096,
                      text == text.trimmingCharacters(in: .whitespacesAndNewlines), !text.contains("\u{0}") else { return nil }
                return text
            }

            package var json: JSONValue {
                switch self {
                case .at(let date): .object(["at": .string(DeskClock.nowISO(date))])
                case .happening(let kind, let subject): .object(["happening": .object(["kind": .string(kind.rawValue), "subject": .string(subject)])])
                case .desk(let handle): .object(["desk": .string(handle)])
                case .row(let row): .object(["row": row.json])
                }
            }

            package var words: String {
                switch self {
                case .at(let date): "the time " + MyQueue.shown(date)
                case .happening(let kind, let subject): kind.rawValue + " happening " + subject
                case .desk(let handle): "a change to Desk item " + handle
                case .row(let row): row.words
                }
            }

            package var arrivesOnce: Bool {
                switch self {
                case .at, .row: true
                case .happening, .desk: false
                }
            }
        }

        package var trigger: Trigger
        package var sourceTime: SourceTime?
        package var since: String
        package let baseline: String?

        init(trigger: Trigger, since: String, baseline: String?) {
            self.trigger = trigger
            self.since = since
            self.baseline = baseline
        }

        init?(_ json: JSONValue) {
            guard let fields = json.objectValue, let value = fields["trigger"], let trigger = Trigger(value),
                  let since = fields["since"]?.stringValue, DeskClock.parseISO(since) != nil,
                  DeskJSON.optionalStringsAreValid(fields, keys: ["baseline"]) else { return nil }
            self.init(trigger: trigger, since: since, baseline: fields["baseline"]?.stringValue)
            if let saved = fields["sourceTime"] {
                guard case .at = trigger, let binding = SourceTime(saved) else { return nil }
                sourceTime = binding
            }
        }

        var json: JSONValue {
            var fields: [String: JSONValue] = ["trigger": trigger.json, "since": .string(since)]
            if let sourceTime { fields["sourceTime"] = sourceTime.json }
            if let baseline { fields["baseline"] = .string(baseline) }
            return .object(fields)
        }
    }

    public init(words: String, when: String, card: String? = nil, action: JSONValue? = nil, source: String? = nil,
                peers: [String] = [], elevated: [String] = [], session: String? = nil, origin: String? = nil, filedAt: String? = nil,
                replyRoute: JSONValue? = nil, rhythm: JSONValue? = nil, until: String? = nil, aim: DeskAim? = nil, say: String? = nil,
                clockStart: String? = nil, scheduledJobID: String? = nil, promiseCaptures: [String] = [], prove: Bool = false,
                fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling? = nil, turn: String? = nil, sourceSession: String? = nil, run: String? = nil) {
        self.words = words; self.when = when; self.card = card
        self.action = action.flatMap { $0 == .null ? nil : Self.plannedAction($0) ?? $0 }
        evidence = Evidence(quote: source, session: sourceSession, turn: turn)
        self.promiseCaptures = promiseCaptures
        self.prove = prove
        self.rhythm = rhythm; self.until = until; self.aim = aim; self.say = say
        self.clockStart = clockStart; self.scheduledJobID = scheduledJobID
        self.peers = peers; self.elevated = elevated; self.session = session
        self.fileAccessCeiling = fileAccessCeiling
        self.origin = origin
        self.filedAt = filedAt
        self.replyRoute = replyRoute
        self.run = run
    }

    init?(fields obj: [String: JSONValue]) {
        guard let words = obj["words"]?.stringValue, let when = obj["when"]?.stringValue,
              !when.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let condition = MyQueue.When(when, card: obj["card"]?.stringValue),
              DeskJSON.optionalStringsAreValid(obj, keys: ["card", "source", "sourceSession", "session", "run", "turn", "origin", "filedAt", "lifeID", "reason", "until", "say",
                  "clockStart", "scheduledJobID", "habitRevision"]),
              let peers = DeskJSON.strings(obj["peers"]),
              let promiseCaptures = DeskJSON.strings(obj["promiseCaptures"]),
              let elevated = DeskJSON.strings(obj["elevated"]) else { return nil }
        let proofOf = (obj["proofOf"]?.arrayValue ?? []).compactMap { DeskThing($0) }
        for key in ["actionRequested", "sayRequested"] where obj[key] != nil && obj[key]?.boolValue == nil { return nil }
        if let report = obj["report"], report != .string("quiet") || obj["say"] != nil || obj["origin"] != .string("person") { return nil }
        if let value = obj["replyRoute"] {
            guard case .object(let route) = value,
                  let surface = route["surface"]?.stringValue, !surface.isEmpty,
                  route.allSatisfy({ ["declaredRemote", "senderIsNotOwner"].contains($0.key) ? $0.value.boolValue != nil : $0.value.stringValue != nil }) else { return nil }
        }
        if let filed = obj["filedAt"]?.stringValue, DeskClock.parseISO(filed) == nil { return nil }
        if let value = obj["rhythm"], value.objectValue == nil { return nil }
        let aim = DeskAim(obj["aim"])
        if obj["aim"] != nil && aim == nil { return nil }
        let best = obj["best"].flatMap(DeskChoice.init)
        if obj["best"] != nil && best == nil { return nil }
        let wait = obj["causalWait"].flatMap(CausalWait.init)
        if obj["causalWait"] != nil {
            guard wait != nil, obj["action"] == nil, obj["say"] == nil, obj["rhythm"] == nil else { return nil }
        }
        if let value = obj["action"] {
            guard value.objectValue != nil, Self.plannedAction(value) == value else { return nil }
        }
        var ceiling: ICloudChatFileAccessPolicy.Ceiling?
        if let value = obj["fileAccessCeiling"] {
            guard let saved = DeskJSON.strings(value).flatMap(ICloudChatFileAccessPolicy.Ceiling.init(saved:)) else { return nil }
            ceiling = saved
        }
        self.init(words: words, when: when, card: obj["card"]?.stringValue, action: obj["action"],
                  source: obj["source"]?.stringValue, peers: peers,
                  elevated: elevated, session: obj["session"]?.stringValue,
                  origin: obj["origin"]?.stringValue, filedAt: obj["filedAt"]?.stringValue, replyRoute: obj["replyRoute"],
                  rhythm: obj["rhythm"], until: obj["until"]?.stringValue, aim: aim, say: obj["say"]?.stringValue,
                  clockStart: obj["clockStart"]?.stringValue, scheduledJobID: obj["scheduledJobID"]?.stringValue,
                  promiseCaptures: promiseCaptures, prove: obj["prove"] == .bool(true), fileAccessCeiling: ceiling, turn: obj["turn"]?.stringValue,
                  sourceSession: obj["sourceSession"]?.stringValue, run: obj["run"]?.stringValue)
        if let flag = obj["ownWork"] {
            guard case .bool(let own) = flag else { return nil }
            ownWork = own
        }
        lifeID = obj["lifeID"]?.stringValue
        if let value = obj["status"] {
            guard let decoded = Status(value, condition: condition) else { return nil }
            status = decoded
        }
        reason = obj["reason"]?.stringValue
        actionRequested = obj["actionRequested"]?.boolValue
        sayRequested = obj["sayRequested"]?.boolValue
        quietReport = obj["report"] == .string("quiet")
        habitRevision = obj["habitRevision"]?.stringValue
        self.best = best
        asFirstAsked = obj["asFirstAsked"]?.boolValue
        self.proofOf = proofOf
        if let saved = obj["sourceTime"] {
            guard case .at = condition, rhythm == nil, let binding = SourceTime(saved) else { return nil }
            sourceTime = binding
        }
        causalWait = wait
    }

    var fields: [String: JSONValue] {
        var obj: [String: JSONValue] = ["words": .string(words), "when": .string(when)]
        DeskJSON.put(("card", card), ("source", source), ("sourceSession", evidence.session), ("turn", turn),
                     ("session", session), ("run", run), ("origin", origin), ("filedAt", filedAt),
                     ("lifeID", lifeID), ("reason", reason), ("until", until), ("say", say),
                     ("clockStart", clockStart), ("scheduledJobID", scheduledJobID), ("habitRevision", habitRevision), in: &obj)
        if let ownWork { obj["ownWork"] = .bool(ownWork) }
        if let aim { obj["aim"] = aim.json }
        if let best { obj["best"] = best.json }
        if let status { obj["status"] = .string(status.stored) }
        if !peers.isEmpty { obj["peers"] = .array(peers.map(JSONValue.string)) }
        if !promiseCaptures.isEmpty { obj["promiseCaptures"] = .array(promiseCaptures.map(JSONValue.string)) }
        if prove { obj["prove"] = .bool(true) }
        if !proofOf.isEmpty { obj["proofOf"] = .array(proofOf.map(\.json)) }
        if !elevated.isEmpty { obj["elevated"] = .array(elevated.map(JSONValue.string)) }
        if let fileAccessCeiling { obj["fileAccessCeiling"] = .array(fileAccessCeiling.saved.map(JSONValue.string)) }
        if quietReport { obj["report"] = .string("quiet") }
        if let replyRoute { obj["replyRoute"] = replyRoute }
        if let rhythm { obj["rhythm"] = rhythm }
        if let action { obj["action"] = action }
        if let actionRequested { obj["actionRequested"] = .bool(actionRequested) }
        if let sayRequested { obj["sayRequested"] = .bool(sayRequested) }
        if let sourceTime { obj["sourceTime"] = sourceTime.json }
        if let causalWait { obj["causalWait"] = causalWait.json }
        if let asFirstAsked { obj["asFirstAsked"] = .bool(asFirstAsked) }
        return obj
    }

    public static func plannedAction(_ value: JSONValue?) -> JSONValue? {
        guard let value, value != .null else { return nil }
        let fields = value.stringValue.map { ["action": JSONValue.string($0)] } ?? value.objectValue
        guard let fields, Set(fields.keys).isSubset(of: ["action", "args", "watch", "news"]),
              let id = fields["action"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty,
              fields["args"] == nil || fields["args"]?.objectValue != nil else { return nil }
        var call: [String: JSONValue] = ["action": .string(id)]
        if let args = fields["args"] { call["args"] = args }
        if let watch = fields["watch"] {
            guard let paths = watch.arrayValue, !paths.isEmpty,
                  paths.allSatisfy({ $0.stringValue?.trimmedNonEmpty != nil }) else { return nil }
            call["watch"] = watch
        }
        if let news = fields["news"] {
            guard call["watch"] != nil, news == .bool(true) else { return nil }
            call["news"] = news
        }
        return .object(call)
    }

    package var ends: MyQueue.Until { MyQueue.Until(until) ?? .once }

    package var keepsNews: Bool { action?.objectValue?["news"] == .bool(true) }
    package var watch: [String]? { action?.objectValue?["watch"]?.arrayValue?.compactMap(\.stringValue) }

    public var actionText: String? { action.flatMap { try? $0.serialize(pretty: false) } }

    public func title(dataRoot: URL) -> String {
        (peers + elevated).allSatisfy { CapabilityLifecycle.ownerTrusts(dataRoot, $0) } ? ownTitle : withheldTitle
    }
    public var ownTitle: String {
        let whole = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard whole.count > 200 else { return whole }
        return TextBoundary.words(whole.prefix(200)).trimmingCharacters(in: .whitespaces) + "…"
    }
    public var withheldTitle: String { "A step from \((peers + elevated).joined(separator: ", "))'s turn" }

    package mutating func narrow(peers: [String], elevated: [String], access: ICloudChatFileAccessPolicy.Ceiling?) {
        self.peers += Set(peers).subtracting(self.peers).sorted()
        self.elevated += Set(elevated).subtracting(self.elevated).sorted()
        if let access, !access.modes.isEmpty { fileAccessCeiling = fileAccessCeiling.map { $0.intersecting(access) } ?? access }
    }

    mutating func preservePromises(of previous: DeskStep) {
        promiseCaptures = previous.promiseCaptures + promiseCaptures.filter { !previous.promiseCaptures.contains($0) }
        if !prove {
            prove = previous.prove
            proofOf = previous.proofOf
        }
        if source == nil || source == previous.source { evidence = previous.evidence }
    }

    func waitsFor(_ trigger: CausalWait.Trigger?, sourceTime: SourceTime?) -> Bool {
        sourceTime.map { causalWait?.sourceTime?.follows($0) == true }
            ?? (causalWait?.sourceTime == nil && causalWait?.trigger == trigger)
    }

    mutating func preserveOrigin(of previous: DeskStep) {
        preservePromises(of: previous)
        asFirstAsked = previous.asFirstAsked.map {
            $0 && (previous.words.trimmedNonEmpty == nil || words == previous.words) && (previous.aim == nil || aim == previous.aim)
        }
        peers = previous.peers + peers.filter { !previous.peers.contains($0) }
        elevated = previous.elevated + elevated.filter { !previous.elevated.contains($0) }
        if let ceiling = previous.fileAccessCeiling {
            fileAccessCeiling = ceiling.intersecting(fileAccessCeiling ?? .init())
        }
        session = previous.session
        run = previous.run
        origin = previous.origin
        ownWork = previous.ownWork
        filedAt = previous.filedAt
        replyRoute = previous.replyRoute
        scheduledJobID = previous.scheduledJobID
        causalWait = previous.causalWait
        habitRevision = action == previous.action || action == nil ? previous.habitRevision : DeskClock.newRefId()
    }

    public var owedToPerson: Bool { origin == "person" && (words.trimmedNonEmpty != nil || say != nil || action != nil) }
}
