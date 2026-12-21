import Foundation
import NativeAgentShared
import CoreFoundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `MemoryManagerLane.swift` | Parses, grounds and validates after-turn memory judgments |

public enum MemoryManagerLane {
    public static let sourcePrefix = "memory-manager"
    public static let confidenceFloor = 0.8
    public static let recallTopK = 8
    public static func fingerprint(_ values: [String]) -> String {
        let text = values.map { "\($0.utf8.count):" + $0 }.joined()
        return SHA256Hex.of(Data(text.utf8))
    }
    public static let pendingCap = 24
    public static let statementCap = 200
    public static let statementFloor = 12
    public static let supersedesKey = "supersedes_memory_id"
    public static let supersedesHashKey = "supersedes_content_hash"
    public static let whyKey = "why_it_matters"
    public static let lane = "fact"


    public static func parse(_ array: [Any]) throws -> [MemoryManagerDecision] {
        for (index, candidate) in array.enumerated() {
            if let object = candidate as? [String: Any], let raw = object["statement"] as? String,
               raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines).count > statementCap {
                throw FoundationModelsError.decodeFailed("memory candidate \(index) exceeds the \(statementCap)-character statement bound")
            }
            if let object = candidate as? [String: Any] {
                do { _ = try contextTopics(object["context_topics"]) } catch {
                    throw FoundationModelsError.decodeFailed("memory candidate \(index): \(error.localizedDescription)")
                }
            }
        }
        let decisions = array.map { ($0 as? [String: Any]).flatMap(decision(from:)) }
        guard !decisions.contains(where: { $0 == nil }) else {
            throw FoundationModelsError.decodeFailed("a memory candidate did not match the declared shape")
        }
        return decisions.compactMap { $0 }
    }

    private static func decision(from object: [String: Any]) -> MemoryManagerDecision? {
        guard let rawStatement = object["statement"] as? String else {
            return nil
        }
        let normalizedStatement = rawStatement
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedStatement.isEmpty, normalizedStatement.count <= statementCap else { return nil }
        let statement = normalizedStatement
        guard let actionRaw = object["action"] as? String,
              let action = MemoryManagerAction(rawValue: actionRaw),
              let kindRaw = object["kind"] as? String, allowedKinds.contains(kindRaw) else { return nil }
        let updatesId = object["updates_id"] as? String
        let evidence = object["standing_evidence"] as? String
        guard let number = object["confidence"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let confidence = number.doubleValue
        guard confidence.isFinite, (0...1).contains(confidence) else { return nil }
        let grounding: MemoryManagerGrounding?
        if let value = object["grounding"] as? [String: Any],
           let sourceRaw = value["source"] as? String, let source = MemoryManagerGrounding.Source(rawValue: sourceRaw),
           let attributionRaw = value["attribution"] as? String,
           let attribution = MemoryManagerGrounding.Attribution(rawValue: attributionRaw),
           let evidence = value["evidence"] as? String,
           let eligible = value["eligible"] as? NSNumber, CFGetTypeID(eligible) == CFBooleanGetTypeID(),
           let standing = value["standing"] as? NSNumber, CFGetTypeID(standing) == CFBooleanGetTypeID() {
            grounding = .init(source: source, attribution: attribution, evidence: evidence,
                              eligible: eligible.boolValue, standing: standing.boolValue)
        } else {
            guard action == .skip else { return nil }
            grounding = nil
        }
        return MemoryManagerDecision(
            statement: statement,
            kind: kindRaw,
            whyItMatters: ((object["why_it_matters"] as? String) ?? "")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            confidence: confidence,
            action: action,
            updatesId: (updatesId?.isEmpty == false) ? updatesId : nil,
            correctionSubject: object["subject"] as? String,
            contextTopics: try? contextTopics(object["context_topics"]),
            standingEvidence: evidence,
            due: due(from: object["due"]),
            grounding: grounding
        )
    }

    private static func contextTopics(_ value: Any?) throws -> [String]? {
        guard let value, !(value is NSNull) else { return nil }
        guard let phrases = value as? [String] else {
            throw MemoryV2Error.underlying("'context_topics' must be an array of phrases")
        }
        return try MemoryCommitArguments.contextTopics(.array(phrases.map(JSONValue.string)), kind: nil)?.compactMap(\.stringValue)
    }

    private static func due(from value: Any?) -> Date? {
        guard let raw = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        let zoned: ISO8601DateFormatter.Options = .withInternetDateTime
        let local = zoned.subtracting(.withTimeZone)
        for options in [zoned, zoned.union(.withFractionalSeconds), local, local.union(.withFractionalSeconds)] {
            formatter.formatOptions = options
            if let date = formatter.date(from: raw) {
                return date > Date() ? date : nil
            }
        }
        return nil
    }

    static let allowedKinds = Set(MemoryKindStamp.writerKinds)

    public static func correctionRejectionReason(
        _ decision: MemoryManagerDecision, userMessage: String, isPeer: Bool, personName: String? = nil,
        assistantName: String, redactedQuotes: Bool = false
    ) -> String? {
        guard !isPeer else { return "a peer cannot author a standing human correction" }
        guard let grounding = decision.grounding, grounding.standing,
              grounding.source == .incoming, grounding.attribution == .speaker,
              let evidence = decision.standingEvidence, evidence == grounding.evidence else {
            return "standing rule lacks the interpretation's direct human attribution and evidence"
        }
        let shown = redactedQuotes ? TurnSecretRedactor.redactText(userMessage) : userMessage
        if let refusal = statementRejectionReason(decision, userMessage: shown, assistantMessage: "") { return refusal }
        let unquoted = unquotedHumanMessage(userMessage)
        let shownUnquoted = redactedQuotes ? TurnSecretRedactor.redactText(unquoted) : unquoted
        guard shownUnquoted.contains(evidence) else { return "quoted instruction is not a standing rule" }
        func components(_ value: String) -> Set<String> {
            Set(value.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        }
        guard let subject = decision.correctionSubject,
              subject.range(of: #"^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$"#, options: .regularExpression) != nil,
              subject.count <= 80,
              personName.map({ components(subject).isDisjoint(with: components($0)) }) ?? true,
              !AdaptiveCandidateHygiene.mentionsAssistant(components(subject), activeName: assistantName, components: components) else {
            return "correction subject must be neutral"
        }
        return nil
    }

    static func unquotedHumanMessage(_ message: String) -> String {
        var text = message
        for pattern in [#"(?s)```.*?```"#, #"(?s)\".*?\""#, #"(?s)“.*?”"#,
                        #"(?s)`[^`]*`"#, #"(?s)‘.*?’"#,
                        #"(?s)(?<![\p{L}\p{N}])'[^']*'(?![\p{L}\p{N}])"#,
                        #"(?m)^\s*>.*$"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return text
    }


    public static func statementRejectionReason(
        _ decision: MemoryManagerDecision,
        userMessage: String,
        assistantMessage: String
    ) -> String? {
        let text = decision.statement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (statementFloor...statementCap).contains(text.count), !text.contains("\n") else {
            return "memory sentence is outside its shape bound"
        }
        guard let grounding = decision.grounding, grounding.eligible,
              !grounding.evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "no eligible attributed grounding from the interpretation"
        }
        switch grounding.source {
        case .incoming:
            guard grounding.attribution == .speaker, userMessage.contains(grounding.evidence) else {
                return "evidence is not attributed to the incoming speaker's exact words"
            }
        case .reply:
            guard grounding.attribution == .agent, assistantMessage.contains(grounding.evidence) else {
                return "evidence is not attributed to the agent's exact reply"
            }
        }
        return nil
    }


    static func resolvingTargets(_ interpretation: AfterTurnInterpretation,
                                 request: MemoryManagerRequest) -> AfterTurnInterpretation {
        guard let memories = interpretation.memories else { return interpretation }
        let decisions = memories.compactMap { decision -> MemoryManagerDecision? in
            guard decision.action == .update || decision.action == .extend else { return decision }
            let kept = request.existing.first { $0.id == decision.updatesId }
            var kind = decision.kind
            if decision.action == .extend {
                guard let kept, let heldKind = kept.kind, ContextCorrectionScope.standingMemoryKinds.contains(heldKind),
                      decision.kind == "preference", decision.due == nil, decision.contextTopics?.isEmpty == false,
                      MemoryStorage.contentHash(kept.content) == MemoryStorage.contentHash(decision.statement) else { return nil }
                kind = heldKind
            }
            let pending = request.pendingTargets.first { $0.id == decision.updatesId }
            let target = kept ?? pending
            return MemoryManagerDecision(
                statement: decision.statement, kind: kind,
                whyItMatters: decision.whyItMatters, confidence: decision.confidence,
                action: decision.action, updatesId: decision.updatesId,
                correctionSubject: decision.correctionSubject, contextTopics: decision.contextTopics,
                standingEvidence: decision.standingEvidence, due: decision.due,
                reviewedTarget: target.map { .init(id: $0.id, fingerprint: contentFingerprint($0.content),
                                                   pending: kept == nil) }, grounding: decision.grounding)
        }
        var resolved = interpretation
        resolved.memories = decisions
        return resolved
    }

    public static func contentFingerprint(_ text: String) -> String {
        SHA256Hex.of(utf8: text)
    }

    public static func metadata(
        for decision: MemoryManagerDecision,
        sessionId: String,
        surface: String,
        observedAt: Date? = nil
    ) -> [String: JSONValue] {
        var meta: [String: JSONValue] = [
            "kind": .string(decision.kind),
            "lane": .string(lane),
            "session_id": .string(sessionId),
            "surface": .string(surface),
            "action": .string(decision.action.rawValue),
            "requires_approval": .bool(true),
        ]
        if !decision.whyItMatters.isEmpty {
            meta[whyKey] = .string(decision.whyItMatters)
        }
        if MemoryKindStamp.agreementKinds.contains(decision.kind), let topics = decision.contextTopics, !topics.isEmpty {
            meta["context_topics"] = .array(topics.map(JSONValue.string))
        }
        let now = Date()
        if let due = decision.due, due > now {
            meta[MemoryDueDateStamp.dueAtKey] = .string(NativeTimestampFormat.plainZulu(due))
            meta[MemoryDueDateStamp.dueSourceKey] = .string("memory_manager")
        }
        if decision.kind == "correction", let subject = decision.correctionSubject {
            meta["correction_subject"] = .string(subject)
            meta["lesson"] = .string(MemoryRecoveryReadout.lesson(metadata: .object(meta), text: decision.statement))
            meta["correction"] = .bool(true)
            meta["standing_evidence"] = decision.standingEvidence.map(JSONValue.string) ?? .null
            if let observedAt {
                meta["observed_at"] = .string(NativeTimestampFormat.fractionalZulu(observedAt))
            }
        }
        if decision.action == .update, let target = decision.reviewedTarget, !target.pending,
           target.id == decision.updatesId, !target.id.isEmpty {
            meta[supersedesKey] = .string(target.id)
            meta[supersedesHashKey] = .string(target.fingerprint)
        }
        return meta
    }
}
