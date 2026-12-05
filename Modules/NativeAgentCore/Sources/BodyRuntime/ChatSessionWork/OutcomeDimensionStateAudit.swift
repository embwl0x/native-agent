import PersistenceCore
// Blueprint: | `OutcomeDimensionStateAudit.swift` | Audit outcome evidence and dimension distributions |

/// Count absent observations separately; a dominant nonterminal state must stay visible rather than look like negative evidence.
public struct OutcomeDimensionStateAudit: Sendable, Equatable {
    public let sourceStatus: String
    public let totalRows: Int
    public let absentObservations: Int
    public let distributions: [String: [OutcomeEvidenceState: Int]]
    public let permanentlyNonterminalDimensions: [String]
    public let rankedLeads: [String]

    public var jsonValue: JSONValue {
        let stateRows = distributions.mapValues { counts in
            JSONValue.object(Dictionary(uniqueKeysWithValues: counts.map {
                ($0.key.rawValue, .int(Int64($0.value)))
            }))
        }
        return .object([
            "status": .string(
                sourceStatus != "measured"
                    ? sourceStatus
                    : (absentObservations > 0 || !rankedLeads.isEmpty
                        ? "degraded" : "ok")
            ),
            "source_status": .string(sourceStatus),
            "assistant_rows": .int(Int64(totalRows)),
            "valid_observations": .int(Int64(totalRows - absentObservations)),
            "absent_observations": .int(Int64(absentObservations)),
            "absent_is_zero": .bool(false),
            "distributions": .object(stateRows),
            "permanently_nonterminal_dimensions": .array(
                permanentlyNonterminalDimensions.map { .string($0) }
            ),
            "ranked_leads": .array(rankedLeads.map { .string($0) }),
        ])
    }

    public static func make(
        _ observations: [ResponseOutcomeObservationV2?],
        sourceStatus: String = "measured"
    ) -> OutcomeDimensionStateAudit {
        var population = Population()
        for observation in observations { population.add(observation) }
        return population.audit(sourceStatus: sourceStatus)
    }

    struct Population {
        var total = 0
        var present = 0
        var distributions = Dictionary(
            uniqueKeysWithValues: ResponseOutcomeObservationV2.requiredDimensionKeys.map {
                ($0, [OutcomeEvidenceState: Int]())
            }
        )
        mutating func add(_ observation: ResponseOutcomeObservationV2?) {
            total += 1
            guard let observation else { return }
            present += 1
            for dimension in ResponseOutcomeObservationV2.requiredDimensionKeys {
                guard let state = observation.dimensionStates[dimension] else { continue }
                distributions[dimension, default: [:]][state, default: 0] += 1
            }
        }

        func audit(sourceStatus: String, populationNote: String? = nil) -> OutcomeDimensionStateAudit {
            let dark = distributions.compactMap { dimension, counts -> String? in
                guard present > 0 else { return nil }
                let dominant = max(counts[.unknown, default: 0], counts[.censored, default: 0])
                return dominant == present ? dimension : nil
            }.sorted()
            let absent = total - present
            var leads = dark.map { "\($0): this dimension has no promoter wired" }
            for (dimension, counts) in distributions where !dark.contains(dimension) && present > 0 {
                let terminal = counts[.observed, default: 0]
                    + counts[.verified, default: 0]
                    + counts[.notApplicable, default: 0]
                if Double(terminal) / Double(present) < 0.05 {
                    leads.append("\(dimension): terminal evidence is sparse (\(terminal)/\(present))")
                }
            }
            leads.sort()
            if absent > 0 {
                leads.insert(
                    "outcome observation absent on \(absent) of \(total) assistant rows",
                    at: 0
                )
            }
            if let populationNote { leads.insert(populationNote, at: 0) }
            return OutcomeDimensionStateAudit(
                sourceStatus: sourceStatus,
                totalRows: total,
                absentObservations: absent,
                distributions: distributions,
                permanentlyNonterminalDimensions: dark,
                rankedLeads: leads
            )
        }
    }
}
