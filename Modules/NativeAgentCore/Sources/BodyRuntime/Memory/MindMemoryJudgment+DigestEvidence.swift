import Foundation
import NativeAgentCore
import MindCore
import NativeAgentShared
import SenseCore
import DeskCore
import PersistenceCore
// Blueprint: | `MindMemoryJudgment+DigestEvidence.swift` | Redact, shape and budget the bounded judgment evidence packet |

extension MindMemoryJudgment {
    static func digestSystem(_ request: MemoryManagerRequest, context: AfterTurnContext?) throws -> SystemPromptSegments {
        let text = try CompletionPolicy("turn-interpretation")
        func policy(_ section: String, _ arguments: String...) throws -> String {
            try text.render(section, arguments)
        }
        let correction = !request.judgmentRejections.isEmpty
        let exchange = !request.careWake && !request.settlesOnly
        func wants(_ part: AfterTurnPart) -> Bool { !correction || request.judges(part) }
        let promises = exchange && wants(.promises), settled = wants(.settled)
        var rules: [String] = [], fields: [String] = []
        if request.settlesOnly {
            rules.append(try policy("settlement-alone"))
        } else if request.careWake {
            if !correction { rules.append(try policy("care-wake")) }
            if wants(.cares) {
                rules.append(try policy("wake-cares", policy("care-questions")))
                fields.append(try policy("wake-cares-shape"))
            }
            if wants(.affect) {
                rules.append(try policy("chosen-register"))
                fields.append(try policy("wake-affect-shape"))
            }
        } else {
            if !correction { rules.append(try policy("exchange")) }
            if wants(.memories) {
                rules.append(try policy("memories"))
                fields.append(try policy("memories-shape", MemoryKindStamp.writerKinds.joined(separator: "|")))
            }
            if wants(.affect) {
                rules.append(try policy("affect", policy("chosen-register")))
                fields.append(try policy("affect-shape"))
            }
            if wants(.caring) {
                rules.append(try policy("caring"))
                fields.append(try policy("caring-shape"))
            }
            if promises {
                rules.append(try policy(settled ? "promises" : "promises-only"))
                rules.append(try policy("undertakings"))
                fields.append(try policy("promises-shape"))
            }
        }
        if promises || settled {
            rules.append(try policy(settled ? "settlement" : "promise-act"))
            rules.append(try policy("acts"))
        }
        if settled {
            if exchange { rules.append(try policy("settlement-exchange")) }
            fields.append(try policy(exchange ? "settled-shape" : "act-shape", policy("settlement-shape")))
        }
        if !fields.isEmpty { rules.append("Reply with {" + fields.joined(separator: ",\n") + "}.") }
        if exchange, !correction { rules.append(try policy("exchange-extra")) }
        if exchange, request.judges(.cares) {
            if context?.cares.isEmpty == false { rules.append(try "\n" + policy("cares", policy("care-questions"))) }
            else if correction { rules.append("No cares shown. Return \"cares\":[] in the object.") }
        }
        return try SystemPromptSegments(stable: policy("system", rules.joined(separator: "\n")), dynamic: "")
    }

    struct Review: Sendable {
        var prompt = ""
        var results: [String: CorrectionTarget] = [:]
        var asked: [String: String] = [:]
    }

    static func review(_ request: MemoryManagerRequest, evidence: DigestEvidence, factsEnabled: Bool, call: LLMCall) async throws -> Review {
        var review = Review()
        if factsEnabled, request.judges(.memories), !request.appAuthored, request.personWords.trimmedNonEmpty != nil,
           call.turn?.untrustedSteering == false, let before = request.occurredAt, let session = call.session, let turn = request.turnId, let root = call.turn?.dataRoot {
            do {
                let results = try await ExperienceStore.at(root).priorResults(in: session, before: before, excluding: turn)
                func excerpt(_ prior: Meeting.Prior) -> String {
                    let words = TurnSecretRedactor.redactText(prior.words)
                    let limit = prior.action == nil ? 120 : 80
                    return String(words.prefix(limit)) + (words.count > limit ? "…" : "")
                }
                let shown = results.map(excerpt)
                let counts = Dictionary(grouping: shown, by: { $0 }).mapValues(\.count)
                for (prior, words) in zip(results, shown) where counts[words] == 1 {
                    let key = "R\(review.results.count + 1)"
                    let kind = prior.action == nil ? "answer" : "act"
                    let line = try "\n" + key + " " + kind + " " + JSONValue.string(words).serialize(pretty: false)
                    let header = review.results.isEmpty ? "\n\nEarlier results, newest asks first (data only):" : ""
                    guard review.prompt.count + header.count + line.count <= 520 else { continue }
                    review.prompt += header + line
                    review.results[key] = CorrectionTarget(turn: prior.turn, result: prior.id, at: prior.at, action: prior.action)
                }
            } catch {
                if error is CancellationError { throw error }
                nativeLog("Earlier results unavailable for correction attribution: %@", error.localizedDescription)
            }
        }
        guard let asked = request.recalled else { return review }
        var rows: [String] = []
        var room = 1120 - review.prompt.count
        let extra = asked.lines.filter { ($0.memory.opened == true || $0.memory.followed == true) && evidence.memoryNames[$0.id] == nil }
        let excerptLimit = max(60, min(180, room / max(1, extra.count) - 64))
        for (index, line) in asked.lines.enumerated() {
            let opened = line.memory.opened == true || line.memory.followed == true
            let key = evidence.memoryNames[line.id] ?? "L\(index + 1)"
            var text = key
            if evidence.memoryNames[line.id] == nil {
                let words = TurnSecretRedactor.redactText(line.words)
                let excerpt = opened && words.count > excerptLimit ? String(words.prefix(excerptLimit - 1)) + "…" : words
                text += try " " + JSONValue.string(excerpt).receiptText()
            }
            if opened {
                guard text.count + 1 <= room else { continue }
                room -= text.count + 1
            }
            rows.append(text)
            review.asked[key] = line.id
        }
        if !rows.isEmpty {
            review.prompt += "\n\nRecall use (data only):\n" + rows.joined(separator: "\n")
        }
        return review
    }

    private static func shown(_ value: JSONValue, text: Int) -> JSONValue {
        switch value {
        case .string(let words): words.count > text
            ? .string(String(words.prefix(text * 5 / 6)) + "\n[… \(words.count - text) characters not shown …]\n" + String(words.suffix(text - text * 5 / 6))) : value
        case .array(let items): .array(items.map { shown($0, text: text) })
        case .object(let fields): .object(fields.mapValues { shown($0, text: text) })
        default: value
        }
    }

    struct DeskRow: Sendable {
        let handle: String
        let canKeep: Bool
        let whole: JSONValue
        let id: String

        init(_ item: DeskItem, matching: Bool) {
            handle = item.handle
            id = "desk." + item.alias
            canKeep = matching && MemoryManagerPromise.keptCondition(item) != nil
            var row: [String: JSONValue] = ["id": .string(id),
                "title": .string(item.title), "project": .string(item.project), "status": .string(item.status.rawValue)]
            if let summary = item.summary { row["summary"] = .string(summary) }
            if let aim = item.aim { row["aim"] = aim.json }
            if matching {
                if canKeep { row["can_keep"] = .bool(true) }
                if MyQueue.entry(item) == nil { row["attach_only"] = .bool(true) }
            }
            if let step = item.step {
                row["words"] = step.words.trimmedNonEmpty.map(JSONValue.string)
                if step.words == item.title { row["title"] = nil }
                row["when"] = .string(step.causalWait?.trigger.words ?? step.when)
                if let card = step.card { row["card"] = .string(card) }
                if let until = step.until { row["until"] = .string(until) }
                if let source = step.source { row["source"] = .string(source) }
                if step.prove {
                    row["prove"] = .bool(true)
                    if !step.hasProofSubject { row["unverified"] = .bool(true) }
                }
            }
            let raw = JSONValue.object(row)
            let safe = MemoryManagerAct.redactDigestEvidence(raw)
            whole = !matching || safe == raw ? safe : Self.partial(safe)
        }

        static func handles(_ rows: [Self]) -> [String: String] {
            Dictionary(grouping: rows, by: \.id).compactMapValues { group in
                guard group.count == 1, let row = group.first, row.whole.objectValue?["id"] == .string(row.id) else { return nil }
                return row.handle
            }
        }

        private static func partial(_ row: JSONValue) -> JSONValue {
            var fields = row.objectValue ?? [:]
            fields["partial"] = .bool(true)
            return .object(fields)
        }

        func brief(matching: Bool) -> JSONValue {
            let short = MindMemoryJudgment.shown(whole, text: 160)
            return !matching || short == whole ? short : Self.partial(short)
        }
    }

    struct DigestEvidence: Sendable {
        let input: JSONValue
        let incoming: String
        let reply: String
        let beliefTarget: String?
        let settlement: String
        let openMoments: String
        let mark: String
        let omitted: String
        let partial: Set<String>
        let memoryLines: [String]
        let memoryNames: [String: String]
        let desk: [String: String]
        let acts: [String: String]
        let encountersWhole: Bool
    }

    private static func digestText(_ row: JSONValue, _ key: String) -> String { row.objectValue?[key]?.stringValue ?? "" }

    private static func digestMemoryLine(_ row: JSONValue) -> String {
        let subject = digestText(row, "subject")
        let kind = digestText(row, "kind")
        return "[\(digestText(row, "id"))] \(digestText(row, "text"))"
            + (MemoryKindStamp.agreementKinds.contains(kind) ? " (\(kind))" : "")
            + (subject.isEmpty ? "" : " (subject: \(subject))")
    }

    private static func digestHistoryLine(_ row: JSONValue) -> String { "\(digestText(row, "speaker")): \(digestText(row, "text"))" }

    private static func digestEncounterLine(_ row: JSONValue) -> String {
        "\(digestText(row, "at")) \(digestText(row, "kind")): \(digestText(row, "why"))"
    }

    private static func digestEvidenceArgument(_ packet: [String: JSONValue]) -> JSONValue {
        func rows(_ value: JSONValue?) -> [JSONValue] {
            if case .array(let rows)? = value { return rows }
            return []
        }
        let caring = packet["caring_context"]?.objectValue
        let mode = packet["mode"]?.stringValue
        let known = rows(packet["known_memories"]), cares = rows(packet["cares"])
        let evidence: [String: JSONValue] = [
            "standingMemories": .string(known.filter { $0.objectValue?["standing"] == .bool(true) }.map(digestMemoryLine).joined(separator: "\n")),
            "recalledMemories": .string(known.filter { $0.objectValue?["standing"] != .bool(true) }.map(digestMemoryLine).joined(separator: "\n")),
            "pendingMemories": .string(rows(packet["pending_memories"]).map(digestMemoryLine).joined(separator: "\n")),
            "cares": .string(cares.map { "[\(digestText($0, "key"))] \(digestText($0, "text"))" }.joined(separator: "\n")),
            "speaker": packet["speaker"] ?? .string(""), "factsEnabled": .string(String(packet["facts_enabled"] == .bool(true))),
            "localTime": packet["local_time"] ?? .string("[absent]"), "timeZone": packet["time_zone"] ?? .string(""),
            "relayed": .string(String(caring?["relayed"] == .bool(true))), "caringEligible": .string(String(caring != nil)),
            "history": .string(rows(caring?["history"]).map(digestHistoryLine).joined(separator: "\n")),
            "encounters": .string(rows(caring?["recent_encounters"]).map(digestEncounterLine).joined(separator: "\n")),
            "work": .string(packet["work"]?.stringValue.map { $0 + "\n" } ?? ""),
            "beliefTarget": packet["belief_target"] ?? .string("[absent]"), "incoming": packet["user_message"] ?? .string(""),
            "reply": packet["assistant_message"] ?? .string(""), "settlement": packet["settlement"] ?? .string(""),
        ]
        return .object(["settlesOnly": .bool(mode == "settlement"), "careWake": .bool(mode == "care_wake"),
            "hasCares": .bool(!cares.isEmpty), "appAuthored": packet["app_authored"] ?? .bool(false),
            "standingAgent": packet["standing_agent"] ?? .bool(false), "evidence": .object(evidence)])
    }

    private static func digestSpeaker(_ request: MemoryManagerRequest, dataRoot: URL) -> String {
        if request.appAuthored { return "the app" }
        guard let attribution = request.attribution else {
            if request.standingAgent { return request.personName ?? "another agent" }
            switch request.origin {
            case .peer?: return request.personName.map { "the contact " + $0 } ?? "another agent"
            case .agent?: return "the agent"
            case .person?: return request.personName ?? "the user"
            case nil: return request.personName ?? "unknown speaker"
            }
        }
        func contact(_ id: String) -> String {
            let name = try? AgentContactIdentity(dataRoot: dataRoot).peerNames["peer:" + id]
            return name.map { "the contact " + $0 } ?? "a contact"
        }
        switch attribution.speaker {
        case .owner: return request.personName ?? "the user"
        case .person: return attribution.personLabel ?? "another sender"
        case .peer(let id):
            let via = attribution.relay.via.map { " through " + $0 } ?? ""
            return contact(id) + via
        case .helper: return attribution.displayName.flatMap(MemoryRoot.validName).map { "the helper " + $0 } ?? "a helper"
        case .body: return "the app"
        case .myself: return "the agent"
        case .unknown:
            guard let door = attribution.relay.contactID else { return "unknown speaker" }
            return "words received through " + contact(door) + "’s door, author not established"
        }
    }

    private static func redacted(_ text: String) -> JSONValue { .string(TurnSecretRedactor.redactText(text)) }
    private static func identifier(_ id: String) throws -> JSONValue {
        guard !id.isEmpty, TurnSecretRedactor.redactText(id) == id else {
            throw PartCallError(code: "bad_digest_policy", message: "The digest needs intact, non-secret evidence IDs.")
        }
        return .string(id)
    }
    private static func name(_ index: Int) -> String { "m\(index + 1)" }
    private typealias DigestMemory = (index: Int, memory: MemoryManagerExistingMemory, text: JSONValue)
    private static func memoryRow(_ item: DigestMemory, standing: Bool? = nil) throws -> JSONValue {
        let (index, memory, text) = item
        _ = try identifier(memory.id)
        var row: [String: JSONValue] = ["id": .string(name(index)), "text": text]
        guard let standing else { return .object(row) }
        row["standing"] = .bool(standing)
        row["kind"] = memory.kind.map(redacted)
        row["subject"] = memory.correctionSubject.map(redacted)
        return .object(row)
    }
    private static func bytes(_ value: JSONValue) throws -> Int { try value.serializedData(pretty: false).count }

    private struct DeskEvidence {
        let rows: [DeskRow]
        let unavailable: String?
        var views: [JSONValue]
        let expansions: [(index: Int, bytes: Int)]

        init(_ request: MemoryManagerRequest) throws {
            let binding = request.judges(.promises) && !request.assistantMessage.isEmpty
            let rows = request.openMoments.map { DeskRow($0, matching: binding) }
            self.rows = rows
            unavailable = request.openMomentsUnavailable
            func cost(_ row: JSONValue) throws -> Int {
                try JSONValue.string(row.receiptText()).serializedData(pretty: false).count
            }
            var expansions: [(index: Int, bytes: Int)] = []
            var views = rows.map { $0.brief(matching: binding) }
            if binding, request.openMomentsUnavailable == nil {
                for i in rows.indices where views[i] != rows[i].whole {
                    let extra = try cost(rows[i].whole) - cost(views[i])
                    if extra <= 0 { views[i] = rows[i].whole }
                    else { expansions.append((i, extra)) }
                }
            }
            self.views = views
            self.expansions = expansions
        }

        var value: JSONValue {
            if let unavailable { return .object(["unavailable": MindMemoryJudgment.redacted(unavailable)]) }
            return .array(views)
        }

        var partial: Set<String> {
            Set(rows.indices.compactMap { views[$0].objectValue?["partial"] == .bool(true) ? rows[$0].handle : nil })
        }

        mutating func expand(room available: Int) -> Int {
            var room = available
            for change in expansions.sorted(by: { $0.bytes < $1.bytes }) where change.bytes <= room {
                views[change.index] = rows[change.index].whole
                room -= change.bytes
            }
            return available - room
        }
    }

    private static func fitOptionalEvidence(_ request: MemoryManagerRequest, numbered: [DigestMemory], standing: [JSONValue],
                                            history: [JSONValue], encounters: [JSONValue],
                                            usesEvidenceArgument: Bool, remaining: inout Int, sizes: inout [String: Int], packet: inout [String: JSONValue]) throws
        -> (pending: [JSONValue], recalled: [JSONValue]) {
        func budget(_ key: String, _ rows: [JSONValue], line: (JSONValue) -> String, afterRows: Bool = false) throws -> [JSONValue] {
            var admitted: [JSONValue] = [], arrayBytes = 2
            for row in rows {
                let byteCount = try usesEvidenceArgument ? bytes(.string(line(row))) - 2 : bytes(row)
                let separator = admitted.isEmpty && (usesEvidenceArgument || !afterRows) ? 0 : 2
                guard byteCount + separator <= remaining else { continue }
                remaining -= byteCount + separator
                arrayBytes += byteCount + (admitted.isEmpty ? 0 : 2)
                admitted.append(row)
            }
            if !usesEvidenceArgument { sizes[key] = arrayBytes }
            return admitted
        }
        let pending = try budget("pending", numbered.dropFirst(request.existing.count).map { try memoryRow($0) }, line: digestMemoryLine)
        let recalled = try budget("recalled", numbered[standing.count..<request.existing.count].map { try memoryRow($0, standing: false) },
            line: digestMemoryLine, afterRows: !standing.isEmpty)
        packet["known_memories"] = .array(standing + recalled)
        packet["pending_memories"] = .array(pending)
        if var row = packet["caring_context"]?.objectValue {
            row["history"] = .array(try budget("history", history, line: digestHistoryLine))
            row["recent_encounters"] = .array(try budget("encounters", encounters, line: digestEncounterLine))
            packet["caring_context"] = .object(row)
        }
        return (pending, recalled)
    }

    static func digestEvidence(_ request: MemoryManagerRequest, context: AfterTurnContext?, turn: Turn,
                                       surface: String, factsEnabled: Bool,
                                       personWords: String, usesEvidenceArgument: Bool, momentsApart: Bool, limit: Int, windowRoom: Int?) throws -> DigestEvidence {
        let correction = !request.judgmentRejections.isEmpty
        let deskNeeded = !correction || request.judges(.promises) || request.judges(.settled)
        let caring = !correction || request.judges(.caring) ? context?.caring : nil
        let exchangeTime = request.occurredAt ?? context?.event.occurredAt
        let cares: [CognitiveCareLine] = request.judges(.cares) ? context?.cares ?? [] : []
        var desk = try DeskEvidence(request)
        var openMomentsText = momentsApart && deskNeeded ? try desk.value.receiptText() : ""
        let incoming = TurnSecretRedactor.redactText(request.userMessage)
        var settlementFields: [String: JSONValue] = [:], acts: [String: String] = [:]
        if deskNeeded {
            let account = told(request.completedActs)
            acts = account.ids
            settlementFields = [
                "open_moments": momentsApart ? .string("shown above, under Open moments") : desk.value,
                "completed_acts": .array(account.rows),
                "caller_reply_delivered": .bool(request.callerReply != nil),
                "completed_acts_unavailable": request.completedActsUnavailable.map { .string(TurnSecretRedactor.redactText($0)) } ?? .null,
                "reply_delivered": .bool(request.replyDelivered)]
            if !request.careWake && !request.settlesOnly && !personWords.isEmpty && personWords.utf8.elementsEqual(incoming.utf8) {
                settlementFields["person_words_from"] = .string("Incoming")
            } else {
                settlementFields["person_words"] = .string(personWords)
            }
        }
        if !correction || request.judges(.memories) || request.judges(.cares) {
            settlementFields["person_reply_delivered"] = .bool(request.personReplyAt != nil)
        }
        var settlement = settlementFields.isEmpty ? "" : try JSONValue.object(settlementFields).receiptText()
        let reply = TurnSecretRedactor.redactText(request.assistantMessage)
        let beliefTarget = request.careWake || !request.judges(.affect) ? nil : context?.beliefReactionTarget.map { TurnSecretRedactor.redactText($0) }
        var frame = [incoming, reply, beliefTarget ?? "", openMomentsText]
        func framed(_ text: String) -> JSONValue {
            let words = TurnSecretRedactor.redactText(text)
            frame.append(words)
            return .string(words)
        }
        let numbered: [DigestMemory] = (request.existing + request.pendingTargets).enumerated().map {
            ($0.offset, $0.element, framed($0.element.wording))
        }
        let standingCount = min(request.existing.count, max(0, request.standing))
        let standing = try numbered.prefix(standingCount).map { try memoryRow($0, standing: true) }
        let speaker = digestSpeaker(request, dataRoot: turn.dataRoot)
        var packet: [String: JSONValue] = [
            "surface": redacted(surface),
            "mode": .string(request.settlesOnly ? "settlement" : request.careWake ? "care_wake" : "exchange"),
            "speaker": redacted(speaker), "app_authored": .bool(request.appAuthored),
            "standing_agent": .bool(request.standingAgent), "facts_enabled": .bool(factsEnabled),
            "user_message": .string(incoming), "assistant_message": .string(reply),
            "time_zone": .string(TimeZone.current.identifier), "settlement": .string(settlement),
            "cares": .array(cares.map { .object(["id": .string($0.id.uuidString), "key": .string($0.key), "text": framed($0.text)]) }),
            "known_memories": .array(standing), "pending_memories": .array([]),
        ]
        if momentsApart { packet["open_moments"] = .string(openMomentsText) }
        let history: [JSONValue] = caring?.context.map {
            .object(["speaker": .string($0.speaker.rawValue), "text": framed($0.text)])
        } ?? []
        let encounters: [JSONValue] = caring?.recentEncounters.map {
            .object(["at": .string($0.at.ISO8601Format()), "kind": .string($0.kind.rawValue), "why": framed($0.why)])
        } ?? []
        let mark = EvidenceFrame.mark(around: frame)
        packet["mark"] = .string(mark)
        if let turnId = request.turnId, !turnId.isEmpty { packet["turn_id"] = try identifier(turnId) }
        packet["session_id"] = try turn.session.map(identifier)
        packet["origin"] = request.origin.map { .string($0.rawValue) }
        if !correction || request.judges(.memories) || request.judges(.promises) || request.judges(.affect) {
            packet["local_time"] = exchangeTime.map { .string(NativeTimestampFormat.zoned($0, in: .current)) }
        }
        packet["belief_target"] = beliefTarget.map(JSONValue.string)
        if let caring {
            packet["caring_context"] = .object(["relayed": .bool(caring.relayed), "at": .string(caring.at.ISO8601Format()),
                "history": .array([]), "recent_encounters": .array([])])
        }
        func shape(_ fields: [String: JSONValue]) -> JSONValue { usesEvidenceArgument ? digestEvidenceArgument(fields) : .object(fields) }
        var sizes: [String: Int] = [:]
        var base = packet
        var measured = ["user_message", "assistant_message", "settlement"]
        if momentsApart { measured.append("open_moments") }
        if !usesEvidenceArgument { measured += ["known_memories", "cares"] }
        for key in measured {
            guard let value = base[key] else { continue }
            sizes[key] = try bytes(value)
            base[key] = .string("")
        }
        var remaining = limit - (try bytes(shape(base))) - sizes.values.reduce(0) { $0 + $1 - 2 }
        if remaining < 0 {
            if deskNeeded, momentsApart { packet["open_moments"] = .string("[]") }
            else if deskNeeded {
                settlementFields["open_moments"] = .array([])
                packet["settlement"] = .string(try JSONValue.object(settlementFields).receiptText())
            }
            let refusal: (code: String, owner: String)
            if try bytes(shape(packet)) <= limit { refusal = ("digest_desk_limit", "open Desk evidence") }
            else {
                packet["known_memories"] = .array([])
                refusal = try bytes(shape(packet)) <= limit ? ("digest_memory_limit", "standing memories")
                    : ("digest_record_limit", "recorded exchange and its required evidence")
            }
            throw PartCallError(code: refusal.code, message: "The \(refusal.owner) exceeds the digest's \(limit)-byte input limit. The moment remains owed.")
        }
        let (pending, recalled) = try fitOptionalEvidence(request, numbered: numbered, standing: standing, history: history, encounters: encounters,
            usesEvidenceArgument: usesEvidenceArgument, remaining: &remaining, sizes: &sizes, packet: &packet)
        if let work = request.took, !correction || request.judges(.cares) {
            let value = redacted(work), count = try bytes(value)
            let cost = usesEvidenceArgument ? count : count + #", "work": "#.utf8.count
            if cost <= remaining {
                packet["work"] = value
                sizes["work"] = count
                remaining -= cost
            }
        }
        let extra = deskNeeded ? desk.expand(room: remaining - (limit - min(limit, windowRoom ?? limit))) : 0
        if extra > 0 {
            sizes[momentsApart ? "open_moments" : "settlement", default: 0] += extra
            if momentsApart {
                openMomentsText = try desk.value.receiptText()
                packet["open_moments"] = .string(openMomentsText)
            } else {
                settlementFields["open_moments"] = desk.value
                settlement = try JSONValue.object(settlementFields).receiptText()
                packet["settlement"] = .string(settlement)
            }
        }
        let caringRow = packet["caring_context"]?.objectValue
        func shownRows(_ key: String) -> Int { caringRow?[key]?.arrayValue?.count ?? 0 }
        let missing = [(request.existing.count - standing.count - recalled.count, "recalled memories"),
                       (request.pendingTargets.count - pending.count, "pending memories"),
                       ((caring?.context.count ?? 0) - shownRows("history"), "prior messages"),
                       ((caring?.recentEncounters.count ?? 0) - shownRows("recent_encounters"), "prior dosed encounters")]
        let omitted = missing.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
        let memories = standing + recalled + pending
        let names = Dictionary(numbered.map { ($0.memory.id, name($0.index)) }, uniquingKeysWith: { _, _ in "" })
        let shown = Set(memories.compactMap { $0.objectValue?["id"]?.stringValue })
        func size(_ key: String, _ value: JSONValue?) -> JSONValue {
            .int(Int64(sizes[key] ?? value.flatMap { try? bytes($0) } ?? 0))
        }
        TurnTraceBus.fireFromContext(kind: "memory.judgment.evidence", surface: surface, payload: .object([
            "limitBytes": .int(Int64(limit)), "standingBytes": size("known_memories", .array(standing)), "recalledBytes": size("recalled", .array(recalled)),
            "pendingBytes": size("pending", .array(pending)), "historyBytes": size("history", caringRow?["history"]),
            "encounterBytes": size("encounters", caringRow?["recent_encounters"]), "careBytes": size("cares", packet["cares"]),
            "incomingBytes": size("user_message", packet["user_message"]), "replyBytes": size("assistant_message", packet["assistant_message"]),
            "openMomentBytes": size("open_moments", settlementFields["open_moments"]), "completedActBytes": size("completed_acts", settlementFields["completed_acts"]),
            "completedActCount": .int(Int64(request.completedActs.count)),
            "settlementBytes": size("settlement", packet["settlement"]), "workBytes": size("work", packet["work"]),
        ]), turn: turn)
        return DigestEvidence(input: shape(packet), incoming: incoming, reply: reply, beliefTarget: beliefTarget, settlement: settlement,
            openMoments: openMomentsText, mark: mark, omitted: omitted, partial: desk.partial,
            memoryLines: memories.map(digestMemoryLine), memoryNames: names.filter { shown.contains($0.value) },
            desk: request.openMomentsUnavailable == nil ? DeskRow.handles(desk.rows) : [:], acts: acts,
            encountersWhole: shownRows("recent_encounters") == caring?.recentEncounters.count ?? 0)
    }
}
