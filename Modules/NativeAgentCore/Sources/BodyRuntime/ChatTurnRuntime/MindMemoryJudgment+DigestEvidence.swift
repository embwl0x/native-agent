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

    /// What the judgment is shown of a record: every text by its opening (five sixths of the allowance) and end, every list by its first rows. The judgment weighs what an
    /// act was, not the bulk it returned; a quote from what is shown is still a quote from the whole record, which is what it is checked against.
    private static func shown(_ value: JSONValue, text: Int, rows: Int) -> JSONValue {
        switch value {
        // A long text keeps its opening and its end, where an outcome is usually said.
        case .string(let words): words.count > text
            ? .string(String(words.prefix(text * 5 / 6)) + "\n[… \(words.count - text) characters not shown …]\n" + String(words.suffix(text - text * 5 / 6))) : value
        case .array(let items): .array(items.prefix(rows).map { shown($0, text: text, rows: rows) })
        case .object(let fields): .object(fields.mapValues { shown($0, text: text, rows: rows) })
        default: value
        }
    }

    private static func shownActs(_ acts: [MemoryManagerAct]) -> JSONValue {
        let wide = JSONValue.array(acts.map { shown($0.record, text: 1_800, rows: 24) })
        if ((try? wide.serializedData(pretty: false).count) ?? .max) <= 24_000 { return wide }
        return .array(acts.map { shown($0.record, text: 1_320, rows: 12) })
    }

    static func deskRows(_ open: [DeskItem]) -> [JSONValue] {
        open.map { item in
            var row: [String: JSONValue] = ["id": .string(item.handle), "label": .string("desk." + item.alias),
                "title": .string(item.title), "project": .string(item.project), "status": .string(item.status.rawValue)]
            if let summary = item.summary { row["summary"] = .string(summary) }
            if let step = item.step {
                row["words"] = .string(step.words)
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
        let memoryLines: [String]
        let shownMemoryIDs: Set<String>
    }

    private static func digestText(_ row: JSONValue, _ key: String) -> String { row.objectValue?[key]?.stringValue ?? "" }

    private static func digestMemoryLine(_ row: JSONValue) -> String {
        let subject = digestText(row, "subject")
        return "[\(digestText(row, "id"))] \(digestText(row, "text"))"
            + (digestText(row, "kind") == "correction" ? " (correction)" : "")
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

    static func digestEvidence(_ request: MemoryManagerRequest, context: AfterTurnContext?, turn: Turn,
                                       surface: String, factsEnabled: Bool, acts: [MemoryManagerAct],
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
        let openMoments = Self.shown(MemoryManagerAct.redactDigestEvidence(.array(Self.deskRows(request.openMoments))), text: 160, rows: .max)
        let openMomentsText = momentsApart ? try openMoments.serialize(pretty: false) : ""
        var settlementFields: [String: JSONValue] = ["person_words": .string(personWords),
            "open_moments": momentsApart ? .string("shown above, under Open moments") : openMoments,
            "completed_acts": Self.shownActs(acts),
            "completed_acts_unavailable": request.completedActsUnavailable.map { .string(TurnSecretRedactor.redactText($0)) } ?? .null,
            "reply_delivered": .bool(request.replyDelivered),
            "person_reply_delivered": .bool(request.personReplyAt != nil)]
        let settlement = try JSONValue.object(settlementFields).serialize(pretty: false)
        let incoming = TurnSecretRedactor.redactText(request.userMessage)
        let reply = TurnSecretRedactor.redactText(request.assistantMessage)
        let beliefTarget = context?.beliefReactionTarget.map { TurnSecretRedactor.redactText($0) }
        let standingCount = max(0, request.standing)
        let standing = try request.existing.prefix(standingCount).map { try memoryRow($0, standing: true) }
        var packet: [String: JSONValue] = [
            "surface": redacted(surface),
            "mode": .string(request.settlesOnly ? "settlement" : request.careWake ? "care_wake" : "exchange"),
            "speaker": redacted(request.personName ?? "the user"), "app_authored": .bool(request.appAuthored),
            "standing_agent": .bool(request.standingAgent), "facts_enabled": .bool(factsEnabled),
            "user_message": .string(incoming), "assistant_message": .string(reply),
            "time_zone": .string(TimeZone.current.identifier), "settlement": .string(settlement),
            "cares": .array(cares.map { .object(["id": .string($0.id.uuidString), "key": .string($0.key), "text": redacted($0.text)]) }),
            "known_memories": .array(standing), "pending_memories": .array([]),
        ]
        if momentsApart { packet["open_moments"] = .string(openMomentsText) }
        if let turnId = request.turnId, !turnId.isEmpty { packet["turn_id"] = try identifier(turnId) }
        packet["session_id"] = try turn.session.map(identifier)
        packet["origin"] = request.origin.map { .string($0.rawValue) }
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
        // Where a judgment's input goes, in bytes and never in words: the measure any trimming of it is decided on.
        func size(_ value: JSONValue?) -> JSONValue { .int(Int64(value.flatMap { try? bytes($0) } ?? 0)) }
        let caringRow = packet["caring_context"]?.objectValue
        TurnTraceBus.fireFromContext(kind: "memory.judgment.evidence", surface: surface, payload: .object([
            "limitBytes": .int(Int64(limit)), "standingBytes": size(.array(standing)), "recalledBytes": size(.array(recalled)),
            "pendingBytes": size(.array(pending)), "historyBytes": size(caringRow?["history"]),
            "encounterBytes": size(caringRow?["recent_encounters"]), "careBytes": size(packet["cares"]),
            "incomingBytes": size(packet["user_message"]), "replyBytes": size(packet["assistant_message"]),
            "openMomentBytes": size(momentsApart ? packet["open_moments"] : settlementFields["open_moments"]), "completedActBytes": size(settlementFields["completed_acts"]),
            "settlementBytes": size(packet["settlement"]), "workBytes": size(packet["work"]),
        ]), turn: turn)
        return DigestEvidence(input: shape(packet), incoming: incoming, reply: reply, beliefTarget: beliefTarget, settlement: settlement,
            openMoments: openMomentsText, memoryLines: memories.map(digestMemoryLine), shownMemoryIDs: Set(memories.compactMap { $0.objectValue?["id"]?.stringValue }))
    }
}
