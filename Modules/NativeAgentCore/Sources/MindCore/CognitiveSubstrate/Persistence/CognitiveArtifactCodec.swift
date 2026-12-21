import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `CognitiveArtifactCodec.swift` | Checked encoding and decoding of cognitive artifacts |

enum CognitiveArtifactCodec {
    struct FieldFailure: Error, CustomStringConvertible {
        let path: String
        var description: String { "invalid cognitive artifact field: " + path }
    }

    static func validate(_ payload: JSONValue, family: String) throws {
        guard case .object(let object) = payload else { throw FieldFailure(path: family) }
        let required: [String]
        switch family {
        case "capsule_presentation": required = ["updatedAt", "soundRutTurnsSinceSurfaced", "remindedOfTurnsSinceSurfaced"]
        case "emotional_consolidation": required = ["ranAt", "reinforced", "calmed"]
        case "affect": required = ["updatedAt", "arousal", "uncertainty", "taskPressure", "socialWarmth"]
        case "disposition": required = ["updatedAt", "valence"]
        case "dream_residue": required = ["claimKeys"]
        case "mind_ledger": required = ["updatedAt", "suppressions", "undo"]
        case "episode": required = ["evidenceNodeIds", "externalEvidenceIds", "lineageId"]
        case "schema_proposal": required = ["confidence", "evidenceNodeIds", "externalEvidenceIds", "lineageId"]
        case "developmental_timeline": required = ["lineageId", "subjectId", "instanceId", "forkMetadata", "externalEvidenceIds"]
        case "reflection_receipt": required = ["requestSourceNodeIds", "requestSourcePeerIds", "requestMaterial", "judgment", "cancelled",
            "dispositionSaveFailed", "estimatedPromptTokens", "estimatedResultTokens", "estimatedCostUnits", "proposalIds"]
        default: required = []
        }
        for key in required where object[key] == nil { throw FieldFailure(path: family + "." + key + " (missing)") }
        func field(_ key: String, nullable: Bool = false, _ valid: (JSONValue) -> Bool) throws {
            guard let value = object[key] else { return }
            if nullable && value == .null { return }
            guard valid(value) else { throw FieldFailure(path: family + "." + key) }
        }
        func strings(_ key: String, uuids: Bool = false, nullable: Bool = false) throws {
            try field(key, nullable: nullable) { value in
                guard case .array(let rows) = value else { return false }
                return rows.allSatisfy {
                    guard case .string(let text) = $0 else { return false }
                    return !uuids || UUID(uuidString: text) != nil
                }
            }
        }
        func string(_ key: String, nullable: Bool = false, uuid: Bool = false) throws {
            try field(key, nullable: nullable) {
                guard case .string(let text) = $0 else { return false }
                return !uuid || UUID(uuidString: text) != nil
            }
        }
        func number(_ fields: [String: JSONValue], _ key: String, range: ClosedRange<Double>? = nil) -> Bool {
            guard let value = fields[key]?.numberValue(coercingStrings: false, finiteOnly: true) else { return false }
            return range.map { $0.contains(value) } ?? true
        }
        func rows(_ key: String, _ valid: ([String: JSONValue]) -> Bool) throws {
            try field(key) {
                guard case .array(let entries) = $0 else { return false }
                return entries.allSatisfy { row in
                    guard case .object(let fields) = row else { return false }
                    return valid(fields)
                }
            }
        }
        if ["affect", "disposition", "mind_ledger"].contains(family) {
            try field("updatedAt") { $0.numberValue(coercingStrings: false, finiteOnly: true) != nil }
        }
        switch family {
        case "capsule_presentation":
            for key in ["updatedAt", "remindedOfLastSurfacedAt", "soundRutLastSurfacedAt", "owedSinceGap", "lastSessionBridgeAt"] {
                try field(key) { $0.numberValue(coercingStrings: false, finiteOnly: true) != nil }
            }
            for key in ["soundRutTurnsSinceSurfaced", "remindedOfTurnsSinceSurfaced"] {
                try field(key) { if case .int(let count) = $0 { return count >= 0 && Int(exactly: count) != nil }; return false }
            }
            try strings("lastSoundEchoNodeIds", uuids: true)
            try field("soundRutSignature") { $0.stringValue.map { $0.contains(":") } == true }
            try field("soundRutEarlyRepeatSpent") { if case .bool = $0 { return true }; return false }
            try field("fingerprintFamily") {
                guard case .string(let family) = $0 else { return false }
                return CognitiveSubstrate.feelingFingerprintWords(family) != nil
            }
            try field("feltHistory") {
                guard case .object(let lines) = $0, lines.count <= CognitiveCapsulePresentationState.feltHistoryCapacity else { return false }
                return lines.allSatisfy { Int($0.key).map { $0 > 0 } == true && ($0.value.stringValue?.count ?? 241) <= 240 }
            }
            for key in ["remindedOfSurfaced", "dreamThemeSurfaced"] {
                try field(key) {
                    guard case .object(let dates) = $0 else { return false }
                    return dates.allSatisfy { id, date in
                        let validID = key == "dreamThemeSurfaced" ? id.count <= 48 : id.utf8.count <= 120
                        return validID && date.numberValue(coercingStrings: false, finiteOnly: true) != nil
                    }
                }
            }
        case "emotional_consolidation":
            guard number(object, "ranAt") else { throw FieldFailure(path: family + ".ranAt") }
            for key in ["reinforced", "calmed"] {
                try field(key) { if case .int(let count) = $0 { return count >= 0 }; return false }
            }
        case "affect":
            try field("chosenRegister", nullable: true) { CognitiveChosenRegister(payload: $0) != nil }
            try field("namedFeeling", nullable: true) { CognitiveAffectState.NamedFeeling(payload: $0) != nil }
            for key in ["arousal", "uncertainty", "taskPressure"] {
                guard number(object, key, range: 0...1) else { throw FieldFailure(path: family + "." + key) }
            }
            guard number(object, "socialWarmth", range: -1...1) else { throw FieldFailure(path: family + ".socialWarmth") }
            for key in ["lastUserPresenceAt", "lastWarmPresenceAt"] {
                try field(key) { $0.numberValue(coercingStrings: false, finiteOnly: true) != nil }
            }
            for key in ["refeltNodes", "refeltRecords"] {
                try field(key) {
                    guard case .object(let dates) = $0 else { return false }
                    return dates.allSatisfy { id, date in
                        let valid = key == "refeltNodes" ? UUID(uuidString: id) != nil
                            : !id.isEmpty && id == MemoryStorage.contextRecordID(id)
                        return valid && date.numberValue(coercingStrings: false, finiteOnly: true) != nil
                    }
                }
            }
            try field("lived") {
                switch $0 {
                case .int(let value): return value >= 0
                case .string(let value): return UInt64(value) != nil
                default: return false
                }
            }
        case "disposition":
            guard number(object, "valence", range: -1...1) else { throw FieldFailure(path: family + ".valence") }
            try strings("dreamNights")
            try field("patternNudgeDays") {
                guard case .object(let claims) = $0 else { return false }
                return claims.values.allSatisfy { if case .string = $0 { return true }; return false }
            }
            try rows("transitions") { row in
                number(row, "at") && number(row, "before", range: -1...1)
                    && number(row, "afterDecay", range: -1...1) && number(row, "afterContribution", range: -1...1)
                    && row["source"]?.stringValue.map { !$0.isEmpty } == true
            }
        case "dream_residue":
            try strings("claimKeys")
            try strings("unconfirmedKeys")
            let residueKeys = ["valence", "mintedAt", "turnsRemaining"]
            if residueKeys.contains(where: { object[$0] != nil }) {
                guard number(object, "valence", range: -1...1), number(object, "mintedAt"),
                      case .int(let turns)? = object["turnsRemaining"], turns > 0, Int(exactly: turns) != nil else {
                    throw FieldFailure(path: family + ".residue")
                }
            }
        case "mind_ledger":
            try rows("suppressions") { row in
                guard let source = row["source"]?.stringValue, CognitiveSubstrate.suppressionSource(source) != nil,
                      number(row, "at"), case .array(let terms)? = row["terms"] else { return false }
                return terms.allSatisfy { if case .string = $0 { return true }; return false }
            }
            try rows("undo") { row in
                guard row["key"] == .string("disposition"), row["what"]?.stringValue != nil,
                      row["stamp"]?.stringValue != nil, number(row, "at"),
                      case .object(let previous)? = row["previous"] else { return false }
                return number(previous, "valence", range: -1...1) && number(previous, "updatedAt")
            }
            if case .array(let undo)? = object["undo"], undo.count > 1 { throw FieldFailure(path: family + ".undo (multiple)") }
        default: break
        }
        for key in ["evidenceNodeIds", "proposalIds", "requestSourceNodeIds"] { try strings(key, uuids: true) }
        for key in ["externalEvidenceIds"] { try strings(key) }
        try strings("requestSourcePeerIds", nullable: true)
        for key in ["lineageId", "subjectId", "instanceId"] { try string(key) }
        try string("artifactId", nullable: true, uuid: true)
        for key in ["confidence", "occurredAt", "createdAt", "requestedAt", "estimatedCostUnits"] {
            try field(key) { $0.numberValue(coercingStrings: false, finiteOnly: true) != nil }
        }
        for key in ["cancelled", "dispositionSaveFailed", "careIntegrationPending", "journalPending"] {
            try field(key) { if case .bool = $0 { return true }; return false }
        }
        for key in ["estimatedPromptTokens", "estimatedResultTokens"] {
            try field(key) { if case .int(let value) = $0 { return value >= 0 && Int(exactly: value) != nil }; return false }
        }
        try field("forkMetadata") {
            guard case .object(let fields) = $0 else { return false }
            return fields.values.allSatisfy { if case .string = $0 { return true }; return false }
        }
        try field("integrationEpoch") { value in
            guard case .int(let epoch) = value else { return false }
            return epoch >= 0
        }
        try string("integrationSkipped")
        try strings("reflectionClaims", uuids: true)
        if let value = object["requestCares"] {
            do { _ = try JSONDecoder().decode([CognitiveCareLine].self, from: value.serializedData(pretty: false)) }
            catch { throw FieldFailure(path: family + ".requestCares: " + String(describing: error)) }
        } else if object["careIntegrationPending"] == .bool(true) {
            throw FieldFailure(path: family + ".requestCares (missing for owed care integration)")
        }
        if let value = object["requestMaterial"] {
            guard case .object(let causes) = value else { throw FieldFailure(path: family + ".requestMaterial") }
            for (key, cause) in causes {
                do {
                    _ = try JSONDecoder().decode(CognitiveReflectionCause.self, from: cause.serializedData(pretty: false))
                } catch { throw FieldFailure(path: family + ".requestMaterial." + key + ": " + String(describing: error)) }
            }
        }
        if let value = object["judgment"], value != .null {
            do {
                let judgment = try JSONDecoder().decode(CognitiveReflectionJudgment.self, from: value.serializedData(pretty: false))
                guard judgment.affect.map({ $0.isFinite && (-1...1).contains($0) }) ?? true else {
                    throw FieldFailure(path: family + ".judgment.affect")
                }
            } catch { throw FieldFailure(path: family + ".judgment: " + String(describing: error)) }
        }
    }
}
