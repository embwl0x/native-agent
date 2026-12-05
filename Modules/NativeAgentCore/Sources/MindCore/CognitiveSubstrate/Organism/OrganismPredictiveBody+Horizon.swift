import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OrganismPredictiveBody+Horizon.swift` | Dated horizons and job-backed peer waits; identity, projection and settlement |


public enum OrganismHorizonSourceKind: String, Codable, Sendable, Equatable, CaseIterable {
    /// Stated plans include named Desk deferrals and unnamed dated memory atoms.
    case statedPlan
    case stagedApproval
    /// Only an unanswered completion may supply this expectation.
    case openQuestion
    case peerReply
}

/// Only an explicit horizon wire key distinguishes horizon rows from ordinary semantic expectations.
public struct OrganismHorizonExpectation: Codable, Sendable, Equatable {
    public let sourceKind: OrganismHorizonSourceKind
    /// Bounded subject — WHO or WHAT the agent is waiting on. Empty only for unnamed memory plans.
    public let label: String
    /// The agent's guess at how it will feel: > 0 looking forward, < 0 dreading, 0 flat. A GUESS, not a measurement — it scales an undertone, never a mood.
    public let valence: Double
    public let peerJobID: String?
    public let concern: String?

    public init(
        sourceKind: OrganismHorizonSourceKind,
        label: String,
        valence: Double,
        peerJobID: String? = nil,
        concern: String? = nil
    ) {
        let jobID = sourceKind == .peerReply ? peerJobID : nil
        self.sourceKind = sourceKind
        self.peerJobID = jobID
        self.label = jobID == nil ? OrganismHorizonRegister.sourceLabel(sourceKind: sourceKind, label: label)
            : String(label.prefix(48))
        self.valence = valence.isFinite ? valence.clampedSigned() : 0
        let trimmedConcern = concern?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.concern = trimmedConcern.flatMap { $0.isEmpty ? nil : String($0.prefix(120)) }
    }
}

public struct OrganismTowardRead: Sendable, Equatable {
    public let label: String
    public let sourceKind: OrganismHorizonSourceKind
    public let valenceSign: Int
    public let dueAt: Date?
    public let peerStartedAt: Date?
    /// An unanswered passed horizon is waiting, never a presumed result.
    public let isOverdue: Bool

    public var displayLabel: String { peerStartedAt != nil ? label : label.replacingOccurrences(of: "-", with: " ") }

    public func peerWaitAge(at now: Date) -> String? {
        guard let start = peerStartedAt else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(fromTimeInterval: min(0, start.timeIntervalSince(now)))
    }
}

public enum OrganismHorizonRegister {
    public enum PeerTransition: String, Sendable {
        case close
        case satisfied
        case violated
    }

    /// Metadata key on the mint signal. Its value is an ARRAY of encoded source tokens (see `encodeSource`) describing the current source inventory. Inventory
    /// absence never proves an outcome.
    public static let metadataKey = "horizonExpectations"
    public static let peerJobsKey = "horizonPeerJobs"
    package static let acknowledgedKey = "horizonAcknowledged"
    package static let epochKey = "horizonEpoch"

    package static func settlementVersion(_ row: OrganismPrediction) -> String {
        SHA256Hex.of(utf8: "\(row.id)|\(row.createdAt.timeIntervalSinceReferenceDate)|\(row.status.rawValue)|\(row.lastUpdatedAt.timeIntervalSinceReferenceDate)")
    }
    public static let maximumPeerJobs = 256
    fileprivate static let undated = Date.distantFuture
    public static let sourceOrgan = "horizon"
    public static let maximumOpen = 8
    public static let maximumHorizon: TimeInterval = 7 * 24 * 60 * 60
    /// Reserved id namespace, so a horizon row can never collide with the correlation-keyed `pending:`/`terminal:` ids or the `semantic:` ones.
    public static let idPrefix = "horizon"
    /// Use a resolution label distinct from prediction-kind strings so felt provenance remains explicit; care admission still applies.
    public static let resolutionPathLabel = "horizonExpectation"
    /// Field separator for source tokens. A peer's display name is the last field.
    private static let separator: Character = "|"

    /// Share canonical time-word recognition with the capsule so a bare time cannot lead as a named subject.
    public static let bareTimeWords: Set<String> = [
        "today", "tonight", "tomorrow", "yesterday", "now", "later", "soon",
        "this morning", "this afternoon", "this evening", "the morning", "the day",
    ]

    public static func canonicalLabel(_ raw: String) -> String {
        OrganismToken.canonicalToken(raw)
    }

    static func sourceLabel(sourceKind: OrganismHorizonSourceKind, label: String) -> String {
        sourceKind == .statedPlan && label.isEmpty ? "" : canonicalLabel(label)
    }

    public static let statedPlanLabelCharacterCap = 32

    /// Share unnamed-plan formatting with memory writes; derive words from due time so stored time labels cannot go stale.
    public static func statedPlanLabel(
        for dueAt: Date, at now: Date, timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.startOfDay(for: dueAt)
        let startOfToday = calendar.startOfDay(for: now)
        let dayCount = calendar.dateComponents([.day], from: startOfToday, to: day).day ?? 0
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        let isoDay = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        var word: String
        switch dayCount {
        case 0: word = "today"
        case 1: word = "tomorrow"
        case 2...6:
            let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            let index = calendar.component(.weekday, from: day) - 1
            word = names.indices.contains(index) ? names[index] : isoDay
        default: word = isoDay
        }
        let time = calendar.dateComponents([.hour, .minute, .second], from: dueAt)
        // Keep day-only wording for end-of-day plans.
        if time.hour != 23 || time.minute != 59 || time.second != 59 {
            word += String(format: " %02d:%02d", time.hour ?? 0, time.minute ?? 0)
        }
        return String(word.prefix(statedPlanLabelCharacterCap))
    }

    /// Named plans keep their source's words; unnamed plans derive time words even when no source scan was due.
    public static func displayLabel(for row: OrganismPrediction, at now: Date) -> String? {
        guard let horizon = row.horizon else { return nil }
        return horizon.sourceKind == .statedPlan && horizon.label.isEmpty
            ? canonicalLabel(statedPlanLabel(for: row.dueAt, at: now))
            : horizon.label
    }

    /// Named source identity survives due-time edits; unnamed atom identity uses whole-second due time.
    public static func rowID(
        sourceKind: OrganismHorizonSourceKind,
        label: String,
        dueAt: Date,
        concern: String? = nil
    ) -> String {
        let identity: String
        if sourceKind == .statedPlan && label.isEmpty {
            identity = "due:\(dueAt.timeIntervalSince1970.rounded())"
        } else if sourceKind == .stagedApproval,
                  let trimmed = concern?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty {
            identity = canonicalLabel(label) + ":" + trimmed
        } else {
            identity = canonicalLabel(label)
        }
        return [idPrefix, sourceKind.rawValue, identity].joined(separator: ":")
    }

    /// Encode kind, due second, valence and bounded label within the metadata string cap.
    public static func encodeSource(
        sourceKind: OrganismHorizonSourceKind,
        label: String,
        valence: Double,
        dueAt: Date,
        concern: String? = nil
    ) -> String {
        let clean = valence.isFinite ? valence.clampedSigned() : 0
        var fields = [
            sourceKind.rawValue,
            String(dueAt.timeIntervalSince1970),
            String(format: "%.2f", clean),
            sourceLabel(sourceKind: sourceKind, label: label),
        ]
        if let rawConcern = concern?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawConcern.isEmpty, !rawConcern.contains(separator) {
            fields.append(String(rawConcern.prefix(120)))
        }
        return fields.joined(separator: String(separator))
    }

    static func decodeSource(
        _ raw: String
    ) -> (sourceKind: OrganismHorizonSourceKind, label: String, valence: Double, dueAt: Date, concern: String?)? {
        let parts = raw.split(separator: separator, omittingEmptySubsequences: false)
        guard (parts.count == 4 || parts.count == 5),
              let sourceKind = OrganismHorizonSourceKind(rawValue: String(parts[0])),
              let epoch = Double(parts[1]), epoch.isFinite,
              let valence = Double(parts[2]), valence.isFinite else { return nil }
        let label = sourceLabel(sourceKind: sourceKind, label: String(parts[3]))
        guard label != "unknown" else { return nil }
        let concern: String?
        if parts.count == 5 {
            let trimmed = String(parts[4]).trimmingCharacters(in: .whitespacesAndNewlines)
            concern = trimmed.isEmpty ? nil : String(trimmed.prefix(120))
        } else {
            concern = nil
        }
        return (sourceKind, label, valence.clampedSigned(), Date(timeIntervalSince1970: epoch), concern)
    }

    public static func encodePeerWait(contactID: String, jobID: String, label: String, startedAt: Date, valence: Double) -> String {
        let display = JSONValueBounding.containsSecretLikeValue(label) ? "[redacted]" : String(label.prefix(48))
        return [contactID, jobID, String(startedAt.timeIntervalSinceReferenceDate), String(valence), display]
            .joined(separator: String(separator))
    }

    public static func encodePeerEnd(contactID: String, jobID: String, transition: PeerTransition, endedAt: Date?) -> String {
        [contactID, jobID, transition.rawValue, endedAt.map { String($0.timeIntervalSinceReferenceDate) } ?? ""]
            .joined(separator: String(separator))
    }

    fileprivate static func decodePeerJob(_ raw: String) -> (id: String, jobID: String, facts: [Substring])? {
        let parts = raw.split(separator: separator, maxSplits: 4, omittingEmptySubsequences: false)
        guard parts.count >= 4 else { return nil }
        let contactID = String(parts[0]), jobID = String(parts[1])
        guard UUID(uuidString: contactID)?.uuidString.lowercased() == contactID,
              jobID.hasPrefix("job-"), UUID(uuidString: String(jobID.dropFirst(4))) != nil else { return nil }
        let id = "\(idPrefix):\(OrganismHorizonSourceKind.peerReply.rawValue):\(contactID):\(jobID)"
        return (id, jobID, Array(parts.dropFirst(2)))
    }


    public static func open(
        in ledger: OrganismPredictionLedger
    ) -> [OrganismPrediction] {
        ledger.predictions.values
            .filter { $0.status == .pending && $0.horizon != nil }
            .sorted { lhs, rhs in
                if lhs.dueAt != rhs.dueAt { return lhs.dueAt < rhs.dueAt }
                return lhs.id < rhs.id
            }
    }

    /// Read terminal horizons before the next mint prunes them so every pending announcement can drain.
    public static func settled(in ledger: OrganismPredictionLedger) -> [OrganismPrediction] {
        ledger.predictions.values
            .filter { $0.horizon != nil && $0.status != .pending }
            .sorted { lhs, rhs in
                if lhs.lastUpdatedAt != rhs.lastUpdatedAt { return lhs.lastUpdatedAt < rhs.lastUpdatedAt }
                return lhs.id < rhs.id
            }
    }

    /// The oldest peer wait leads; otherwise read nearest due time with stable id ties.
    public static func toward(
        in ledger: OrganismPredictionLedger,
        at now: Date
    ) -> OrganismTowardRead? {
        let rows = open(in: ledger)
        let peer = rows.filter { $0.horizon?.peerJobID != nil }.min {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        }
        // Bare time words do not name a horizon; the next named horizon leads.
        guard let row = peer ?? rows.first(where: { row in
            guard let label = displayLabel(for: row, at: now) else { return false }
            return !Self.bareTimeWords.contains(label.replacingOccurrences(of: "-", with: " "))
        }), let horizon = row.horizon,
            let label = displayLabel(for: row, at: now) else { return nil }
        let sign: Int = horizon.valence > 0 ? 1 : (horizon.valence < 0 ? -1 : 0)
        return OrganismTowardRead(
            label: label,
            sourceKind: horizon.sourceKind,
            valenceSign: sign,
            dueAt: peer == nil ? row.dueAt : nil,
            peerStartedAt: peer?.createdAt,
            isOverdue: peer == nil && row.dueAt <= now
        )
    }
}

extension OrganismPredictiveBody {
    /// Horizon refresh changes and sweeps only horizon rows; the somatic path would falsely count calendar reads as physiology or operational misses.
    public static func applyingHorizonRefresh(
        signal: SomaticSignal,
        to ledger: OrganismPredictionLedger,
        chemicalState: ChemicalState,
        at now: Date
    ) -> (ledger: OrganismPredictionLedger, chemicalState: ChemicalState) {
        var nextLedger = ledger
        applyHorizonSources(signal: signal, ledger: &nextLedger)
        applyPeerJobs(signal: signal, ledger: &nextLedger)
        for id in nextLedger.predictions.keys.sorted() {
            guard var row = nextLedger.predictions[id],
                  row.horizon != nil,
                  row.horizon?.peerJobID == nil,
                  row.status == .pending,
                  row.dueAt < now else { continue }
            _ = applyExpiryTransition(to: &row, at: now)
            nextLedger.predictions[id] = row
            nextLedger.expiredCount = min(nextLedger.expiredCount, Int.max - 1) + 1
        }
        nextLedger.lastUpdatedAt = max(nextLedger.lastUpdatedAt ?? .distantPast, now)
        return (nextLedger, chemicalState)
    }

    /// Prune announced terminals, then refresh or mint present sources. Missing sources retain uncertainty until their real due instant. Neither a complete
    /// inventory nor an empty one establishes an outcome. At most eight open dated rows remain; overflow evicts the farthest without a verdict.
    private static func applyHorizonSources(
        signal: SomaticSignal,
        ledger: inout OrganismPredictionLedger
    ) {
        guard case .array(let rawSources)? = signal.metadata[OrganismHorizonRegister.metadataKey] else {
            return
        }
        let now = signal.occurredAt

        let acknowledged = Set(signal.metadata[OrganismHorizonRegister.acknowledgedKey]?.arrayValue?.compactMap(\.stringValue) ?? [])
        for row in OrganismHorizonRegister.settled(in: ledger) where acknowledged.contains(OrganismHorizonRegister.settlementVersion(row)) {
            ledger.predictions.removeValue(forKey: row.id)
        }

        // Overdue sources may refresh an existing horizon but cannot mint anticipation the body never held; future sources may mint within the week.
        var mintable: [(id: String, horizon: OrganismHorizonExpectation, dueAt: Date)] = []
        var overdue: [(id: String, horizon: OrganismHorizonExpectation, dueAt: Date)] = []
        var seen: Set<String> = []
        for raw in rawSources {
            guard case .string(let token) = raw,
                  let source = OrganismHorizonRegister.decodeSource(token) else { continue }
            guard source.dueAt.timeIntervalSince(now) <= OrganismHorizonRegister.maximumHorizon
            else { continue }
            let id = OrganismHorizonRegister.rowID(
                sourceKind: source.sourceKind,
                label: source.label,
                dueAt: source.dueAt,
                concern: source.concern
            )
            guard !seen.contains(id) else { continue }
            seen.insert(id)
            let entry = (
                id: id,
                horizon: OrganismHorizonExpectation(
                    sourceKind: source.sourceKind,
                    label: source.label,
                    valence: source.valence,
                    concern: source.concern
                ),
                dueAt: source.dueAt
            )
            if source.dueAt > now { mintable.append(entry) } else { overdue.append(entry) }
        }
        mintable.sort { lhs, rhs in
            if lhs.dueAt != rhs.dueAt { return lhs.dueAt < rhs.dueAt }
            return lhs.id < rhs.id
        }
        // The cap belongs to the things the agent can still look toward. An overdue entry costs no slot — it is presence, not expectation.
        mintable = Array(mintable.prefix(OrganismHorizonRegister.maximumOpen))
        for source in overdue {
            guard var existing = ledger.predictions[source.id],
                  existing.status == .pending,
                  now >= existing.lastUpdatedAt else { continue }
            existing.dueAt = source.dueAt
            existing.horizon = source.horizon
            existing.lastUpdatedAt = now
            ledger.predictions[source.id] = existing
        }

        for source in mintable {
            if var existing = ledger.predictions[source.id] {
                guard existing.status == .pending, now >= existing.lastUpdatedAt else { continue }
                existing.dueAt = source.dueAt
                existing.horizon = source.horizon
                existing.confidence = horizonConfidence(for: source.horizon)
                existing.uncertainty = horizonUncertainty(for: source.horizon)
                existing.lastUpdatedAt = now
                ledger.predictions[source.id] = existing
                continue
            }
            ledger.predictions[source.id] = OrganismPrediction(
                id: source.id,
                kind: .semanticExpectation,
                sourceOrgan: "\(OrganismHorizonRegister.sourceOrgan).\(source.horizon.label)",
                createdAt: now,
                dueAt: source.dueAt,
                confidence: horizonConfidence(for: source.horizon),
                uncertainty: horizonUncertainty(for: source.horizon),
                lastUpdatedAt: now,
                horizon: source.horizon
            )
        }

        let openRows = OrganismHorizonRegister.open(in: ledger).filter { $0.horizon?.peerJobID == nil }
        if openRows.count > OrganismHorizonRegister.maximumOpen {
            for stale in openRows.suffix(openRows.count - OrganismHorizonRegister.maximumOpen) {
                ledger.predictions.removeValue(forKey: stale.id)
            }
        }
    }

    private static func applyPeerJobs(signal: SomaticSignal, ledger: inout OrganismPredictionLedger) {
        guard let peer = signal.metadata[OrganismHorizonRegister.peerJobsKey]?.objectValue,
              let jobs = peer["updates"]?.arrayValue, let missing = peer["missing"]?.arrayValue else { return }
        let missingIDs = Set(missing.compactMap(\.stringValue))
        for (id, row) in ledger.predictions where row.status == .pending {
            if let jobID = row.horizon?.peerJobID, missingIDs.contains(jobID) {
                ledger.predictions.removeValue(forKey: id)
            }
        }
        for token in jobs {
            guard let raw = token.stringValue, let job = OrganismHorizonRegister.decodePeerJob(raw) else { continue }
            if job.facts.count == 2 {
                guard var row = ledger.predictions[job.id], row.status == .pending,
                      row.horizon?.peerJobID == job.jobID,
                      let end = OrganismHorizonRegister.PeerTransition(rawValue: String(job.facts[0])) else { continue }
                if end == .close {
                    ledger.predictions.removeValue(forKey: job.id)
                } else {
                    row.status = end == .satisfied ? .satisfied : .violated
                    if let ended = Double(job.facts[1]), ended.isFinite {
                        row.lastUpdatedAt = Date(timeIntervalSinceReferenceDate: ended)
                    } else {
                        row.lastUpdatedAt = signal.occurredAt
                    }
                    ledger.predictions[job.id] = row
                }
                continue
            }
            guard ledger.predictions[job.id] == nil, job.facts.count == 3,
                  let started = Double(job.facts[0]), started.isFinite,
                  let valence = Double(job.facts[1]), valence.isFinite,
                  !job.facts[2].isEmpty else { continue }
            let horizon = OrganismHorizonExpectation(sourceKind: .peerReply, label: String(job.facts[2]),
                                                    valence: valence, peerJobID: job.jobID)
            ledger.predictions[job.id] = OrganismPrediction(
                id: job.id,
                kind: .semanticExpectation,
                sourceOrgan: "\(OrganismHorizonRegister.sourceOrgan).\(OrganismHorizonSourceKind.peerReply.rawValue)",
                createdAt: Date(timeIntervalSinceReferenceDate: started),
                dueAt: OrganismHorizonRegister.undated,
                confidence: horizonConfidence(for: horizon),
                uncertainty: horizonUncertainty(for: horizon),
                lastUpdatedAt: signal.occurredAt,
                horizon: horizon
            )
        }
    }

    /// Lean even odds by guessed valence so a hoped-for failure can disappoint without treating an expected bad result as disappointment.
    private static func horizonConfidence(for horizon: OrganismHorizonExpectation) -> Double {
        OrganismBodyConfidence.clamp(0.5 + 0.45 * horizon.valence)
    }

    private static func horizonUncertainty(for horizon: OrganismHorizonExpectation) -> Double {
        OrganismBodyConfidence.clamp(0.5 - 0.25 * abs(horizon.valence))
    }
}
