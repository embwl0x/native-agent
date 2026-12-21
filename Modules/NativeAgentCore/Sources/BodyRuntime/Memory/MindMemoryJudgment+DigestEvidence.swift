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
        let caresShape = #","cares":[{"care":"c1","about":null,"between":false,"moved":0.0,"by":"them","felt":"...","note":"...","open":null,"closes":false,"stance":null,"shared":null}]"#
        let stable = try completionPolicy("turn-interpretation", section: "system", arguments: [
            completionPolicy("turn-interpretation", section: "rules"),
            MemoryKindStamp.writerKinds.joined(separator: "|"),
            caresShape,
        ])
        let dynamic = try request.settlesOnly ? completionPolicy("turn-interpretation", section: "settlement-alone")
            : request.careWake ? completionPolicy("turn-interpretation", section: "care-wake-cares")
            : context?.cares.isEmpty == false ? completionPolicy("turn-interpretation", section: "cares") : ""
        return SystemPromptSegments(stable: stable, dynamic: dynamic)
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

    static func keptConditions(_ items: [DeskItem]) -> [String: String] {
        Dictionary(items.compactMap { item -> (String, String)? in
            MemoryManagerPromise.keptCondition(item).map { (item.handle, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    static func deskRows(_ open: [DeskItem], keptConditions: [String: String]? = nil, oneCopy: Bool = false) -> [JSONValue] {
        open.map { item in
            var row: [String: JSONValue] = ["id": .string(item.handle), "label": .string("desk." + item.alias),
                "title": .string(item.title), "project": .string(item.project), "status": .string(item.status.rawValue)]
            if let summary = item.summary { row["summary"] = .string(summary) }
            if let keptConditions { row["can_keep"] = .bool(keptConditions[item.handle] != nil) }
            if let step = item.step {
                row["words"] = step.words.trimmedNonEmpty.map(JSONValue.string)
                if oneCopy, step.words == item.title { row["title"] = nil }
                row["when"] = .string(step.when)
                if let card = step.card { row["card"] = .string(card) }
                if let until = step.until { row["until"] = .string(until) }
                if let source = step.source { row["source"] = .string(source) }
            }
            return .object(row)
        }
    }

    struct DigestEvidence: Sendable {
        let input: JSONValue
        let incoming: String
        let reply: String
        let beliefTarget: String?
        let settlement: String
        let openMoments: String
        let partial: Set<String>
        let memoryLines: [String]
        let shownMemoryIDs: Set<String>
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

    private static func digestSpeaker(_ request: MemoryManagerRequest, dataRoot: URL) -> (name: String, origin: MemoryManagerRequest.Origin?) {
        guard let attribution = request.attribution, !request.appAuthored else {
            return (request.personName ?? "the user", request.origin)
        }
        func contact(_ id: String) -> String {
            let name = try? AgentContactIdentity(dataRoot: dataRoot).peerNames["peer:" + id]
            return name.map { "the contact " + $0 } ?? "a contact"
        }
        switch attribution.speaker {
        case .owner: return ("the user", .person)
        case .person: return ("a sender on " + attribution.relay.surface, .person)
        case .peer(let id):
            let via = attribution.relay.via.map { " through " + $0 } ?? ""
            return (contact(id) + via, .peer)
        case .helper: return ("a helper", .peer)
        case .body: return ("the app", .agent)
        case .myself: return ("the agent", .agent)
        case .unknown:
            guard let door = attribution.relay.contactID else { return ("unknown speaker", nil) }
            return ("words received through " + contact(door) + "’s door, author not established", nil)
        }
    }

    static func digestEvidence(_ request: MemoryManagerRequest, context: AfterTurnContext?, turn: Turn,
                                       surface: String, factsEnabled: Bool,
                                       personWords: String, usesEvidenceArgument: Bool, momentsApart: Bool, limit: Int) throws -> DigestEvidence {
        func redacted(_ text: String) -> JSONValue { .string(TurnSecretRedactor.redactText(text)) }
        func identifier(_ id: String) throws -> JSONValue {
            guard !id.isEmpty, TurnSecretRedactor.redactText(id) == id else {
                throw PartCallError(code: "bad_digest_policy", message: "The digest needs intact, non-secret evidence IDs.")
            }
            return .string(id)
        }
        func memoryRow(_ memory: MemoryManagerExistingMemory, standing: Bool) throws -> JSONValue {
            var row: [String: JSONValue] = ["id": try identifier(memory.id), "text": redacted(memory.content),
                "standing": .bool(standing)]
            row["kind"] = memory.kind.map(redacted)
            row["subject"] = memory.correctionSubject.map(redacted)
            return .object(row)
        }
        let clock = ISO8601DateFormatter()
        clock.timeZone = .current
        let exchangeTime = request.occurredAt ?? context?.event.occurredAt
        let cares: [CognitiveCareLine] = request.settlesOnly ? [] : context?.cares ?? []
        let binding = request.judges(.promises) && !request.settlesOnly && !request.careWake && !request.assistantMessage.isEmpty
        let conditions = binding ? Self.keptConditions(request.openMoments) : nil
        let rows = Self.deskRows(request.openMoments, keptConditions: conditions, oneCopy: true)
        var partial = Set<String>()
        let openMoments = JSONValue.array(zip(request.openMoments, rows).map { item, row in
            let safe = MemoryManagerAct.redactDigestEvidence(row)
            var fields = Self.shown(safe, text: 160).objectValue ?? [:]
            guard binding else { return .object(fields) }
            for key in ["title", "words", "summary"] {
                if let value = safe.objectValue?[key] { fields[key] = Self.shown(value, text: 800) }
            }
            if ["id", "title", "words", "summary", "when", "card", "until"].contains(where: { fields[$0] != row.objectValue?[$0] }) {
                fields["partial"] = .bool(true)
                partial.insert(item.handle)
            }
            return .object(fields)
        })
        let openMomentsText = momentsApart ? try openMoments.serialize(pretty: false) : ""
        var settlementFields: [String: JSONValue] = ["person_words": .string(personWords),
            "open_moments": momentsApart ? .string("shown above, under Open moments") : openMoments,
            "completed_acts": .array(request.completedActs.map(\.record)),
            "caller_reply_delivered": .bool(request.callerReply != nil),
            "completed_acts_unavailable": request.completedActsUnavailable.map { .string(TurnSecretRedactor.redactText($0)) } ?? .null,
            "reply_delivered": .bool(request.replyDelivered),
            "person_reply_delivered": .bool(request.personReplyAt != nil)]
        let settlement = try JSONValue.object(settlementFields).serialize(pretty: false)
        let incoming = TurnSecretRedactor.redactText(request.userMessage)
        let reply = TurnSecretRedactor.redactText(request.assistantMessage)
        let beliefTarget = context?.beliefReactionTarget.map { TurnSecretRedactor.redactText($0) }
        let standingCount = max(0, request.standing)
        let standing = try request.existing.prefix(standingCount).map { try memoryRow($0, standing: true) }
        let speaker = digestSpeaker(request, dataRoot: turn.dataRoot)
        var packet: [String: JSONValue] = [
            "surface": redacted(surface),
            "mode": .string(request.settlesOnly ? "settlement" : request.careWake ? "care_wake" : "exchange"),
            "speaker": redacted(speaker.name), "app_authored": .bool(request.appAuthored),
            "standing_agent": .bool(request.standingAgent), "facts_enabled": .bool(factsEnabled),
            "user_message": .string(incoming), "assistant_message": .string(reply),
            "time_zone": .string(TimeZone.current.identifier), "settlement": .string(settlement),
            "cares": .array(cares.map { .object(["id": .string($0.id.uuidString), "key": .string($0.key), "text": redacted($0.text)]) }),
            "known_memories": .array(standing), "pending_memories": .array([]),
        ]
        if momentsApart { packet["open_moments"] = .string(openMomentsText) }
        if let turnId = request.turnId, !turnId.isEmpty { packet["turn_id"] = try identifier(turnId) }
        packet["session_id"] = try turn.session.map(identifier)
        packet["origin"] = speaker.origin.map { .string($0.rawValue) }
        packet["local_time"] = exchangeTime.map { .string(clock.string(from: $0)) }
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
                packet["settlement"] = .string(try JSONValue.object(settlementFields).serialize(pretty: false))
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
        let pending = try budget(request.pendingTargets.map {
            .object(["id": try identifier($0.id), "text": redacted($0.content)])
        }, line: digestMemoryLine)
        let recalled = try budget(request.existing.dropFirst(standingCount).map { try memoryRow($0, standing: false) },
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
        let memories = standing + recalled + pending
        func size(_ value: JSONValue?) -> JSONValue { .int(Int64(value.flatMap { try? bytes($0) } ?? 0)) }
        let caringRow = packet["caring_context"]?.objectValue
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
            openMoments: openMomentsText, partial: partial,
            memoryLines: memories.map(digestMemoryLine), shownMemoryIDs: Set(memories.compactMap { $0.objectValue?["id"]?.stringValue }))
    }
}
