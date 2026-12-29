import Foundation
import MindCore
import NativeAgentShared
import NativeAgentCore
import DeskCore
import PersistenceCore
import SenseCore
// Blueprint: | `DeskWaitReading+Moment.swift` | Read Desk and queue moments together, binding words and ids before filing one schedule or the first of several causes |

extension DeskWaitReading {
    typealias Trigger = DeskStep.CausalWait.Trigger

    struct Reading {
        let turn: Turn
        let promise: CognitiveMomentTurn?

        func ended(_ issue: ToolFailureError) -> any Error {
            if promise != nil { return AlreadyArrived() }
            return issue
        }
    }

    struct AlreadyArrived: Error {}

    struct Moment: Sendable {
        var when = MyQueue.When.ownTurn
        var rhythm: JSONValue?
        var source: DeskStep.SourceTime?
        var cause: Trigger?
        var wait: DeskStep.CausalWait?
    }

    static func instant(_ text: String, at exchange: Date?) -> Date? {
        guard text != "keep", text.lowercased() != "now", !DeskStore.isNumber(text),
              AppToolExecutor.relativeSeconds(text) == nil,
              let timing = try? AppToolExecutor.queueTiming(.string(text), field: "when", now: exchange ?? Date()),
              case .at(let date)? = MyQueue.When(timing.text) else { return nil }
        return date
    }

    static func invalid(_ field: String, _ words: String) -> ToolFailureError {
        ToolFailureError(words, argumentPath: "$." + field, effects: .none, owner: "Desk", code: "invalid_input")
    }

    static func moment(_ inputs: [(String, JSONValue)], now: Date, store: DeskStore, turn: Turn,
                       scheduled: Bool = false, watch: Bool = false, promise: CognitiveMomentTurn? = nil) async throws -> Moment {
        let reading = Reading(turn: turn, promise: promise)
        var parts: [(String, JSONValue)] = []
        for (field, value) in inputs where value != .null {
            let values = value.arrayValue ?? [value]
            guard !values.isEmpty else { throw refusal(field) }
            parts += values.map { (field, $0) }
        }
        guard !parts.isEmpty else { return Moment() }
        var triggers: [Trigger] = []
        var sources: [Int: DeskStep.SourceTime] = [:]
        var rhythm: JSONValue?
        for (field, value) in parts {
            let plan = parts.count == 1 && (field == "when" || scheduled)
            let one = try await read(value, field: field, now: now, store: store, reading: reading, watch: watch)
            let trigger: Trigger
            if let repeatOn = one.rhythm {
                guard rhythm == nil else { throw invalid(field, "Two rhythms conflict here, so I need one rhythm.") }
                rhythm = repeatOn
                if parts.count == 1, field != "on" { return one }
                guard let next = SchedulerJobNormalizer.nextOccurrence(repeatOn, after: now) else { throw refusal(field) }
                trigger = .at(next)
            } else if let cause = one.cause {
                trigger = cause
            } else {
                if case .at(let date) = one.when, date <= now { throw reading.ended(invalid(field, "That moment has already passed.")) }
                if plan {
                    if promise != nil, case .userWrites(let about?) = one.when,
                       DeskWaitRow.userBinding(about)?.kind == .card, let row = one.when.row {
                        _ = try await checked(.row(row), field: field, dataRoot: store.dataRoot, reading: reading)
                    }
                    return one
                }
                switch one.when {
                case .at(let date): trigger = .at(date)
                case .news(let words): trigger = .news(words)
                case .signal(let name): trigger = .signal(name)
                case .ownTurn where field != "on" && parts.count == 1: return one
                default:
                    guard let row = one.when.row else { throw refusal(field) }
                    trigger = try await checked(.row(row), field: field, dataRoot: store.dataRoot, reading: reading)
                }
            }
            sources[triggers.count] = one.source
            triggers.append(trigger)
        }
        var wait = DeskStep.CausalWait(trigger: triggers.count == 1 ? triggers[0] : .first(triggers), since: DeskClock.nowISO(now))
        wait.sources = sources
        try wait.name { try speakerName($1, dataRoot: store.dataRoot) }
        return Moment(wait: wait)
    }

    private static func read(_ raw: JSONValue, field: String, now: Date, store: DeskStore, reading: Reading, watch: Bool) async throws -> Moment {
        let root = store.dataRoot
        let value = cause(raw) ?? raw
        if let request = DeskStep.SourceTime.Request(value) {
            let bound = try await QueueSourceTime.bind(request, field: field, dataRoot: root)
            return Moment(when: .at(bound.date), source: bound.source)
        }
        if let fields = value.objectValue, DeskStep.SourceTime.Edge.allCases.contains(where: { fields[$0.rawValue] != nil }) {
            throw invalid(field, "I need one event or reminder id with an optional occurrence and whole minutes.")
        }
        if let misfit = Trigger.misfit(value) { throw invalid(field + "." + misfit.field, "Give \(misfit.field) \(misfit.takes).") }
        if let fields = value.objectValue, fields.count == 1, let about = fields["about"]?.trimmedString, let topic = subject(about) {
            return Moment(when: .userWrites(about: topic))
        }
        if let fields = value.objectValue, fields.count == 1, let number = fields["desk"]?.exactIntegerValue {
            return held(.desk(String(number)))
        }
        if let fields = value.objectValue, fields["at"] == nil, let trigger = Trigger(value) {
            switch trigger {
            case .signal(let name): return try await signal(name, field: field, store: store, reading: reading, watch: watch)
            case .news(let words): return Moment(when: .news(words))
            case .settled(let id): return try await words(id, field: field, store: store, reading: reading)
            default: return held(try await checked(trigger, field: field, dataRoot: root, reading: reading))
            }
        }
        if let fields = value.objectValue, fields["happening"] != nil || fields["desk"] != nil || fields["row"] != nil {
            throw invalid(field, "I need a Desk id, a valid row or a happening with a known kind and an exact subject.")
        }
        if let fields = value.objectValue, fields.count == 1, let id = (fields["id"] ?? fields["handle"])?.scalarText {
            return try await words(id, field: field, store: store, reading: reading)
        }
        if let text = value.scalarText, DeskStore.isNumber(text) {
            return try await words(text, field: field, store: store, reading: reading)
        }
        let timing: (text: String?, rhythm: JSONValue?)
        do { timing = try AppToolExecutor.queueTiming(value, field: "when", now: now) }
        catch { throw invalid(field, error.localizedDescription) }
        if let rhythm = timing.rhythm { return Moment(when: .every, rhythm: rhythm) }
        guard let text = timing.text else { throw refusal(field) }
        if text.lowercased() == "now" { return Moment() }
        if let when = MyQueue.When(said: text) {
            if case .news(let subject) = when, reading.promise != nil {
                return try await words(subject, field: field, store: store, reading: reading)
            }
            if case .signal(let name) = when { return try await signal(name, field: field, store: store, reading: reading, watch: watch) }
            if case .every = when { throw invalid(field, "I need a rhythm like every 2 hours, every Sunday at 8:00 PM or 0 20 * * 0.") }
            return Moment(when: when)
        }
        return try await words(text, field: field, store: store, reading: reading)
    }

    private static func signal(_ name: String, field: String, store: DeskStore, reading: Reading, watch: Bool) async throws -> Moment {
        guard MyQueue.When("on " + name) != nil else { throw refusal(field) }
        let signal: String
        do { signal = try await AppToolExecutor.queueSignal(name, store: store, turn: reading.turn) }
        catch let issue as AppToolExecutor.QueueRefusal {
            throw invalid(field, issue.answer.objectValue?["detail"]?.stringValue ?? cannotArrive)
        }
        if !watch {
            if signal.hasPrefix("source.changed:") || signal.hasPrefix("session.changed:") {
                throw invalid(field, "I need a watch to listen for this signal.")
            }
            if signal.hasPrefix("desk.changed:") {
                let id = String(signal.dropFirst("desk.changed:".count))
                if let promise = reading.promise, let item = try await store.liveState().exactItem(id) {
                    let since = promise.repliedAt ?? promise.occurredAt
                    if item.status.isTerminal || since.map({ at in DeskClock.parseISO(item.updatedAt).map { $0 > at } == true }) == true {
                        throw AlreadyArrived()
                    }
                }
                return held(.desk(id))
            }
            if signal.hasPrefix("happening:") {
                let parts = signal.split(separator: ":", maxSplits: 2)
                guard parts.count == 3, let kind = Happening.Kind(rawValue: String(parts[1])) else { throw refusal(field) }
                return held(.happening(kind, subject: String(parts[2])))
            }
            if (reading.promise != nil && !signal.hasPrefix("file.changed:")) || (signal.contains(where: \.isWhitespace) && !signal.contains(":")) {
                return try await words(signal, field: field, store: store, reading: reading)
            }
        }
        return Moment(when: .signal(signal))
    }

    private static func held(_ trigger: Trigger) -> Moment { Moment(cause: trigger) }

    static func looksLikeID(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace) else { return false }
        return UUID(uuidString: text) != nil || DeskStore.isNumber(text) || text.lowercased().hasPrefix("desk.") || text.hasPrefix("desk_")
            || text.hasPrefix("job-") || text.contains(":") && !text.hasPrefix("about:")
    }

    static func subject(_ text: String) -> String? {
        let filler = text.range(of: "^(?:some|any)thing (?:new )?(?:about|regarding) ", options: [.regularExpression, .caseInsensitive])
        let words = text.hasPrefix("about:") ? text : "about:" + text[(filler?.upperBound ?? text.startIndex)...]
        return DeskWaitRow.userBinding(words) == nil ? nil : words
    }

    private static func words(_ text: String, field: String, store: DeskStore, reading: Reading) async throws -> Moment {
        let root = store.dataRoot
        if text.hasPrefix("conversation:") { return try await identifier(text, field: field, store: store, reading: reading) }
        if DeskWaitRow.userBinding(text) != nil {
            return Moment(when: .userWrites(about: text))
        }
        if OwnerAttentionPolicy.canonicalWaitingOn(text, dataRoot: root) == "owner" { return Moment(when: .userWrites(about: nil)) }
        if let door = MyQueue.Door(rawValue: text.lowercased()) { return Moment(when: .userWrites(about: door.rawValue)) }
        if ["here", "away"].contains(text.lowercased()) { return Moment(when: text.lowercased() == "here" ? .userHere : .userAway) }
        if text.hasPrefix(Happening.retoldPrefix) {
            if let batch = try await ExperienceStore.at(root).returnBatch(text) {
                guard batch.ended == nil else { throw reading.ended(invalid(field, "That return has already ended.")) }
                return held(.settled(text))
            }
            let id = String(text.dropFirst(Happening.retoldPrefix.count))
            if let original = try await experience(id, dataRoot: root), let event = original.happening {
                let retold = Happening.id(once: "told:" + event.once)
                if let report = try await experience(retold, dataRoot: root) {
                    guard report.isOpen else { throw reading.ended(invalid(field, "That return has already ended.")) }
                    return held(.settled(report.id))
                }
                guard original.isOpen else { throw reading.ended(invalid(field, "That return has already ended.")) }
                return held(.settled(original.id))
            }
            if looksLikeID(id) {
                return try await identifier(id, field: field, store: store, reading: reading)
            }
            throw invalid(field, "I need the id of an open return.")
        }
        if looksLikeID(text) || text.hasPrefix("file.changed:") || text.hasPrefix("page:") || text.hasPrefix("#") {
            return try await identifier(text, field: field, store: store, reading: reading)
        }
        if let match = try await named(text, dataRoot: root, reading: reading, field: field) { return held(match) }
        if text.hasPrefix("about "), let topic = subject(String(text.dropFirst(6))) { return Moment(when: .userWrites(about: topic)) }
        return try await sentence(text, field: field, store: store, reading: reading)
    }

    private static func identifier(_ text: String, field: String, store: DeskStore, reading: Reading) async throws -> Moment {
        let root = store.dataRoot
        if let target = try await store.liveState().exactItem(DeskState.reference(text)) {
            guard !target.status.isTerminal else { throw reading.ended(invalid(field, "That Desk item has already ended.")) }
            return held(.settled(target.handle))
        }
        if reading.promise != nil, text.hasPrefix("desk_"), try await store.archivedRecord(text) != nil { throw AlreadyArrived() }
        if text.hasPrefix("job:") || text.hasPrefix("job-") || text.hasPrefix("wake:") || text.hasPrefix("phone:request:") {
            guard let row = DeskWaitRow(kind: .result, about: text) else { throw refusal(field) }
            return held(try await checked(.row(row), field: field, dataRoot: root, reading: reading))
        }
        if text.hasPrefix("send:") || text.hasPrefix("conversation:") {
            guard let row = DeskWaitRow(kind: .message, about: text) else { throw refusal(field) }
            return held(try await checked(.row(row), field: field, dataRoot: root, reading: reading))
        }
        if text.hasPrefix("happening:"), let record = try await experience(text, dataRoot: root) {
            guard record.isOpen else { throw reading.ended(invalid(field, "That record has already settled.")) }
            return held(.settled(record.id))
        }
        if text.hasPrefix("happening:") || text.hasPrefix("file.changed:") || text.hasPrefix("desk.changed:") {
            return try await signal(text, field: field, store: store, reading: reading, watch: false)
        }
        if try await sent(text, dataRoot: root) != nil, let row = DeskWaitRow(kind: .message, about: text) {
            return held(try await checked(.row(row), field: field, dataRoot: root, reading: reading))
        }
        let id = text.hasPrefix("exp:") ? String(text.dropFirst(4)) : text.hasPrefix("approval:") ? String(text.dropFirst(9)) : text
        var found = try await experience(id, dataRoot: root)
        if found == nil { found = try await experience("interaction:" + id, dataRoot: root) }
        if let record = found {
            guard record.isOpen else { throw reading.ended(invalid(field, "That record has already settled.")) }
            if record.owes["decide"] != nil, let row = DeskWaitRow(kind: .answer, about: record.id) {
                return held(try await checked(.row(row), field: field, dataRoot: root, reading: reading))
            }
            return held(.settled(record.id))
        }
        if let match = try await named(text, dataRoot: root, reading: reading, field: field) { return held(match) }
        throw invalid(field, "I need a known id for work that can still come back.")
    }

    private static func sentence(_ text: String, field: String, store: DeskStore, reading: Reading) async throws -> Moment {
        let root = store.dataRoot
        let lower = text.lowercased()
        if lower.hasPrefix("when_user_messages "), let topic = subject(String(text.dropFirst("when_user_messages ".count))) {
            return Moment(when: .userWrites(about: topic))
        }
        guard !["at ", "every ", "cron ", "in ", "when_", "after_card"].contains(where: lower.hasPrefix),
              text.contains(where: \.isLetter) else { throw refusal(field) }
        let split = [" about:", " about ", " regarding ", " mentions ", " brings up ", " says ", " confirms "].compactMap {
            text.range(of: $0, options: .caseInsensitive)
        }.min { $0.lowerBound < $1.lowerBound }
        let head = split.map { String(text[..<$0.lowerBound]) } ?? text
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”"))
        let topic = split.flatMap { subject(String(text[$0.upperBound...]).trimmingCharacters(in: trim)) }
        let tokens = head.split(whereSeparator: \.isWhitespace).map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ",.?!()\"")) }
        if let binding = tokens.first(where: { DeskWaitRow.userBinding($0) != nil }) {
            return Moment(when: .userWrites(about: binding))
        }
        if let id = tokens.first(where: { !DeskStore.isNumber($0) && !$0.hasSuffix(":") && looksLikeID($0) }) {
            guard id != text else { throw refusal(field) }
            return try await words(id, field: field, store: store, reading: reading)
        }
        if let i = tokens.firstIndex(where: { ["card", "approval"].contains($0.lowercased()) }), i + 1 < tokens.count,
           let row = DeskWaitRow(kind: .answer, about: tokens[i + 1]), try await experience("interaction:" + tokens[i + 1], dataRoot: root) != nil {
            return held(try await checked(.row(row), field: field, dataRoot: root, reading: reading))
        }
        if let i = tokens.firstIndex(where: { $0.lowercased() == "desk" }),
           let token = tokens.dropFirst(i + 1).drop(while: { $0.lowercased() == "item" }).first {
            let number = DeskState.reference(token)
            if DeskStore.isNumber(number) { return try await identifier(number, field: field, store: store, reading: reading) }
        }
        if let address = tokens.first(where: { $0.contains("@") || $0.hasPrefix("+") }),
           Happening.Letter.address(address) != nil, let row = DeskWaitRow(kind: .message, who: address) {
            guard topic == nil else {
                throw invalid(field, "A message from an address is waited for by its sender alone, so nothing was saved. Leave out what it is about, and read it when it comes.")
            }
            return held(try await checked(.row(row), field: field, dataRoot: root, reading: reading))
        }
        let speaker = tokens.contains { $0.lowercased() == "speaker" } ? reading.promise?.attribution : nil
        let owner = speaker?.speaker == .owner || OwnerAttentionPolicy.leadsWithOwnerName(head, dataRoot: root) || tokens.contains {
            ["owner", "user", "human"].contains($0.lowercased()) || OwnerAttentionPolicy.canonicalWaitingOn($0, dataRoot: root) == "owner"
        }
        var speakers: [String] = []
        if let speaker, speaker.isCorrespondent, speaker.speaker != .owner {
            speakers = [speaker.speakerKey]
        } else if !owner {
            let peers = try AgentPeerStore(dataRoot: root).list().filter { peer in
                peer.names.contains { !head.ranges(naming: $0).isEmpty }
            }
            let bots = try BotDefinitionStore(dataRoot: root).list().filter { !head.ranges(naming: $0.name).isEmpty }
            speakers = peers.map { "peer:" + $0.id } + bots.map { "bot:" + $0.id.uuidString }
            if speakers.isEmpty, let from = head.range(of: "from ", options: .caseInsensitive) {
                let name = String(head[from.upperBound...])
                if let who = try AgentPeerStore(dataRoot: root).readingContact(name, field: field) { speakers = [who] }
                else if topic == nil, let job = try commission(who: nil, name: name, dataRoot: root, reading: reading) {
                    return held(job)
                }
            }
        }
        guard speakers.count <= 1 else { throw invalid(field, "I need one speaker per message condition.") }
        if let who = speakers.first {
            let subjectWords = topic ?? (lower.hasPrefix("if ") ? subject(String(text.dropFirst(3))) : nil)
            return held(try await message(who, topic: subjectWords, field: field, dataRoot: root, reading: reading))
        }
        if owner {
            let doing = head.lowercased()
            if doing.contains("arriv") || doing.contains(" is here") || doing.contains("comes back") { return Moment(when: .userHere) }
            if doing.contains("leaves") || doing.contains("away") { return Moment(when: .userAway) }
            return Moment(when: .userWrites(about: topic))
        }
        if reading.promise != nil { return Moment(when: .news(text)) }
        if let topic, head.range(of: " from ", options: .caseInsensitive) == nil, ["a message ", "a question ", "when asked ", "when a message "].contains(where: lower.hasPrefix) { return Moment(when: .userWrites(about: topic)) }
        guard tokens.count > 1 else { throw refusal(field) }
        guard topic == nil || tokens.contains(where: { $0.lowercased() == "news" }) else {
            throw invalid(field, "I know no contact by a name in those words, so nothing was saved. Name the contact, or give {news:\"…\"} to wait for news of it.")
        }
        return Moment(when: .news(text))
    }
}
