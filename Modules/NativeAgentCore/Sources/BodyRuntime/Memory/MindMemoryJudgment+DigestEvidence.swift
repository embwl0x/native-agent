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
        func policy(_ section: String, _ arguments: String...) throws -> String {
            try completionPolicy("turn-interpretation", section: section, arguments: arguments)
        }
        let settlement = try policy("settlement"), shape = try policy("settlement-shape")
        var rules = if request.settlesOnly { try policy("settlement-alone", settlement, shape) }
        else if request.careWake { try policy("care-wake", policy("care-questions"), policy("chosen-register"), settlement, shape) }
        else { try policy("exchange", policy("chosen-register"), settlement, MemoryKindStamp.writerKinds.joined(separator: "|"), shape) }
        if !request.careWake, request.judges(.cares), context?.cares.isEmpty == false {
            rules += try "\n\n" + policy("cares", policy("care-questions"))
        }
        return try SystemPromptSegments(stable: policy("system", rules), dynamic: "")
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
                row["when"] = .string(step.when)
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
        guard let attribution = request.attribution, !request.appAuthored else {
            return request.personName ?? "the user"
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

    static func digestEvidence(_ request: MemoryManagerRequest, context: AfterTurnContext?, turn: Turn,
                                       surface: String, factsEnabled: Bool,
                                       personWords: String, usesEvidenceArgument: Bool, momentsApart: Bool, limit: Int, windowRoom: Int?) throws -> DigestEvidence {
        func redacted(_ text: String) -> JSONValue { .string(TurnSecretRedactor.redactText(text)) }
        func identifier(_ id: String) throws -> JSONValue {
            guard !id.isEmpty, TurnSecretRedactor.redactText(id) == id else {
                throw PartCallError(code: "bad_digest_policy", message: "The digest needs intact, non-secret evidence IDs.")
            }
            return .string(id)
        }
        let existing = request.existing + request.pendingTargets
        let numbered = Array(existing.enumerated())
        func name(_ index: Int) -> String { "m\(index + 1)" }
        func memoryRow(_ index: Int, _ memory: MemoryManagerExistingMemory, standing: Bool? = nil) throws -> JSONValue {
            _ = try identifier(memory.id)
            var row: [String: JSONValue] = ["id": .string(name(index)), "text": redacted(memory.content)]
            guard let standing else { return .object(row) }
            row["standing"] = .bool(standing)
            row["kind"] = memory.kind.map(redacted)
            row["subject"] = memory.correctionSubject.map(redacted)
            return .object(row)
        }
        let exchangeTime = request.occurredAt ?? context?.event.occurredAt
        let cares: [CognitiveCareLine] = request.judges(.cares) ? context?.cares ?? [] : []
        let binding = request.judges(.promises) && !request.assistantMessage.isEmpty
        let rows = request.openMoments.map { DeskRow($0, matching: binding) }
        func cost(_ row: JSONValue) throws -> Int {
            try JSONValue.string(row.receiptText()).serializedData(pretty: false).count
        }
        var views = rows.map { $0.brief(matching: binding) }
        var expansions: [(index: Int, bytes: Int)] = []
        if binding, request.openMomentsUnavailable == nil {
            for i in rows.indices where views[i] != rows[i].whole {
                let extra = try cost(rows[i].whole) - cost(views[i])
                if extra <= 0 { views[i] = rows[i].whole }
                else { expansions.append((i, extra)) }
            }
        }
        func desk() -> JSONValue {
            if let cause = request.openMomentsUnavailable { return .object(["unavailable": redacted(cause)]) }
            return .array(views)
        }
        var openMomentsText = momentsApart ? try desk().receiptText() : ""
        let incoming = TurnSecretRedactor.redactText(request.userMessage)
        let (completed, acts) = told(request.completedActs)
        var settlementFields: [String: JSONValue] = [
            "open_moments": momentsApart ? .string("shown above, under Open moments") : desk(),
            "completed_acts": .array(completed),
            "caller_reply_delivered": .bool(request.callerReply != nil),
            "completed_acts_unavailable": request.completedActsUnavailable.map { .string(TurnSecretRedactor.redactText($0)) } ?? .null,
            "reply_delivered": .bool(request.replyDelivered),
            "person_reply_delivered": .bool(request.personReplyAt != nil)]
        if !request.careWake && !request.settlesOnly && !personWords.isEmpty && personWords.utf8.elementsEqual(incoming.utf8) {
            settlementFields["person_words_from"] = .string("Incoming")
        } else {
            settlementFields["person_words"] = .string(personWords)
        }
        var settlement = try JSONValue.object(settlementFields).receiptText()
        let reply = TurnSecretRedactor.redactText(request.assistantMessage)
        let beliefTarget = request.careWake || !request.judges(.affect) ? nil : context?.beliefReactionTarget.map { TurnSecretRedactor.redactText($0) }
        let standingCount = min(request.existing.count, max(0, request.standing))
        let standing = try numbered.prefix(standingCount).map { try memoryRow($0.offset, $0.element, standing: true) }
        let speaker = digestSpeaker(request, dataRoot: turn.dataRoot)
        var packet: [String: JSONValue] = [
            "surface": redacted(surface),
            "mode": .string(request.settlesOnly ? "settlement" : request.careWake ? "care_wake" : "exchange"),
            "speaker": redacted(speaker), "app_authored": .bool(request.appAuthored),
            "standing_agent": .bool(request.standingAgent), "facts_enabled": .bool(factsEnabled),
            "user_message": .string(incoming), "assistant_message": .string(reply),
            "time_zone": .string(TimeZone.current.identifier), "settlement": .string(settlement),
            "cares": .array(cares.map { .object(["id": .string($0.id.uuidString), "key": .string($0.key), "text": redacted($0.text)]) }),
            "known_memories": .array(standing), "pending_memories": .array([]),
        ]
        if momentsApart { packet["open_moments"] = .string(openMomentsText) }
        let mark = EvidenceFrame.mark(around: [incoming, reply, beliefTarget ?? "", openMomentsText]
            + existing.map { TurnSecretRedactor.redactText($0.content) }
            + cares.map { TurnSecretRedactor.redactText($0.text) }
            + (context?.caring?.context.map { TurnSecretRedactor.redactText($0.text) } ?? [])
            + (context?.caring?.recentEncounters.map { TurnSecretRedactor.redactText($0.why) } ?? []))
        packet["mark"] = .string(mark)
        if let turnId = request.turnId, !turnId.isEmpty { packet["turn_id"] = try identifier(turnId) }
        packet["session_id"] = try turn.session.map(identifier)
        packet["origin"] = request.origin.map { .string($0.rawValue) }
        packet["local_time"] = exchangeTime.map { .string(NativeTimestampFormat.zoned($0, in: .current)) }
        packet["belief_target"] = beliefTarget.map(JSONValue.string)
        if let caring = context?.caring {
            packet["caring_context"] = .object(["relayed": .bool(caring.relayed), "at": .string(caring.at.ISO8601Format()),
                "history": .array([]), "recent_encounters": .array([])])
        }
        func shape(_ fields: [String: JSONValue]) -> JSONValue { usesEvidenceArgument ? digestEvidenceArgument(fields) : .object(fields) }
        func bytes(_ value: JSONValue) throws -> Int { try value.serializedData(pretty: false).count }
        var remaining = limit - (try bytes(shape(packet)))
        if remaining < 0 {
            if momentsApart { packet["open_moments"] = .string("[]") }
            else {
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
        func budget(_ rows: [JSONValue], line: (JSONValue) -> String, afterRows: Bool = false) throws -> [JSONValue] {
            var admitted: [JSONValue] = []
            for row in rows {
                let byteCount = try usesEvidenceArgument ? bytes(.string(line(row))) - 2 : bytes(row)
                let separator = admitted.isEmpty && (usesEvidenceArgument || !afterRows) ? 0 : 2
                guard byteCount + separator <= remaining else { continue }
                remaining -= byteCount + separator
                admitted.append(row)
            }
            return admitted
        }
        let pending = try budget(numbered.dropFirst(request.existing.count).map { try memoryRow($0.offset, $0.element) }, line: digestMemoryLine)
        let recalled = try budget(numbered[standingCount..<request.existing.count].map { try memoryRow($0.offset, $0.element, standing: false) },
            line: digestMemoryLine, afterRows: !standing.isEmpty)
        packet["known_memories"] = .array(standing + recalled)
        packet["pending_memories"] = .array(pending)
        if let caring = context?.caring, var row = packet["caring_context"]?.objectValue {
            row["history"] = .array(try budget(caring.context.map {
                .object(["speaker": .string($0.speaker.rawValue), "text": redacted($0.text)])
            }, line: digestHistoryLine))
            row["recent_encounters"] = .array(try budget(caring.recentEncounters.map {
                .object(["at": .string($0.at.ISO8601Format()), "kind": .string($0.kind.rawValue), "why": redacted($0.why)])
            }, line: digestEncounterLine))
            packet["caring_context"] = .object(row)
        }
        if let work = request.took {
            packet["work"] = redacted(work)
            if try bytes(shape(packet)) > limit { packet["work"] = nil }
        }
        if !expansions.isEmpty {
            var room = min(limit, windowRoom ?? limit) - (try bytes(shape(packet)))
            for change in expansions.sorted(by: { $0.bytes < $1.bytes }) where change.bytes <= room {
                views[change.index] = rows[change.index].whole
                room -= change.bytes
            }
            if momentsApart {
                openMomentsText = try desk().receiptText()
                packet["open_moments"] = .string(openMomentsText)
            } else {
                settlementFields["open_moments"] = desk()
                settlement = try JSONValue.object(settlementFields).receiptText()
                packet["settlement"] = .string(settlement)
            }
        }
        let partial = Set(rows.indices.compactMap { i in
            views[i].objectValue?["partial"] == .bool(true) ? rows[i].handle : nil
        })
        let caringRow = packet["caring_context"]?.objectValue
        func shownRows(_ key: String) -> Int { caringRow?[key]?.arrayValue?.count ?? 0 }
        let missing = [(request.existing.count - standing.count - recalled.count, "recalled memories"),
                       (request.pendingTargets.count - pending.count, "pending memories"),
                       ((context?.caring?.context.count ?? 0) - shownRows("history"), "prior messages"),
                       ((context?.caring?.recentEncounters.count ?? 0) - shownRows("recent_encounters"), "prior dosed encounters")]
        let omitted = missing.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
        let memories = standing + recalled + pending
        let names = Dictionary(numbered.map { ($0.element.id, name($0.offset)) }, uniquingKeysWith: { _, _ in "" })
        let shown = Set(memories.compactMap { $0.objectValue?["id"]?.stringValue })
        func size(_ value: JSONValue?) -> JSONValue { .int(Int64(value.flatMap { try? bytes($0) } ?? 0)) }
        TurnTraceBus.fireFromContext(kind: "memory.judgment.evidence", surface: surface, payload: .object([
            "limitBytes": .int(Int64(limit)), "standingBytes": size(.array(standing)), "recalledBytes": size(.array(recalled)),
            "pendingBytes": size(.array(pending)), "historyBytes": size(caringRow?["history"]),
            "encounterBytes": size(caringRow?["recent_encounters"]), "careBytes": size(packet["cares"]),
            "incomingBytes": size(packet["user_message"]), "replyBytes": size(packet["assistant_message"]),
            "openMomentBytes": size(momentsApart ? packet["open_moments"] : settlementFields["open_moments"]), "completedActBytes": size(settlementFields["completed_acts"]),
            "completedActCount": .int(Int64(request.completedActs.count)),
            "settlementBytes": size(packet["settlement"]), "workBytes": size(packet["work"]),
        ]), turn: turn)
        return DigestEvidence(input: shape(packet), incoming: incoming, reply: reply, beliefTarget: beliefTarget, settlement: settlement,
            openMoments: openMomentsText, mark: mark, omitted: omitted, partial: partial,
            memoryLines: memories.map(digestMemoryLine), memoryNames: names.filter { shown.contains($0.value) },
            desk: request.openMomentsUnavailable == nil ? DeskRow.handles(rows) : [:], acts: acts,
            encountersWhole: shownRows("recent_encounters") == context?.caring?.recentEncounters.count ?? 0)
    }
}
