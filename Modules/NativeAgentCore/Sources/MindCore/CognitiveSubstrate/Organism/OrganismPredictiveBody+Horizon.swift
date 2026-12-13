import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OrganismPredictiveBody+Horizon.swift` | Dated horizons and job-backed peer waits; identity, projection and settlement |


public enum OrganismHorizonSourceKind: String, Codable, Sendable, Equatable, CaseIterable {
    case statedPlan
    case stagedApproval
    case openQuestion
    case peerReply
}

public struct OrganismHorizonExpectation: Codable, Sendable, Equatable {
    public let sourceKind: OrganismHorizonSourceKind
    public let label: String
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
    public static let idPrefix = "horizon"
    public static let resolutionPathLabel = "horizonExpectation"
    private static let separator: Character = "|"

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
        if time.hour != 23 || time.minute != 59 || time.second != 59 {
            word += String(format: " %02d:%02d", time.hour ?? 0, time.minute ?? 0)
        }
        return String(word.prefix(statedPlanLabelCharacterCap))
    }

    public static func displayLabel(for row: OrganismPrediction, at now: Date) -> String? {
        guard let horizon = row.horizon else { return nil }
        return horizon.sourceKind == .statedPlan && horizon.label.isEmpty
            ? canonicalLabel(statedPlanLabel(for: row.dueAt, at: now))
            : horizon.label
    }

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

    fileprivate struct DatedSource {
        let sourceKind: OrganismHorizonSourceKind
        let label: String
        let valence: Double
        let dueAt: Date
        let concern: String?

        var expectation: OrganismHorizonExpectation {
            OrganismHorizonExpectation(sourceKind: sourceKind, label: label, valence: valence, concern: concern)
        }
    }

    fileprivate static func decodeSource(_ raw: String) -> DatedSource? {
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
        return DatedSource(
            sourceKind: sourceKind, label: label, valence: valence.clampedSigned(),
            dueAt: Date(timeIntervalSince1970: epoch), concern: concern)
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

    public static func settled(in ledger: OrganismPredictionLedger) -> [OrganismPrediction] {
        ledger.predictions.values
            .filter { $0.horizon != nil && $0.status != .pending }
            .sorted { lhs, rhs in
                if lhs.lastUpdatedAt != rhs.lastUpdatedAt { return lhs.lastUpdatedAt < rhs.lastUpdatedAt }
                return lhs.id < rhs.id
            }
    }

    public static func toward(
        in ledger: OrganismPredictionLedger,
        at now: Date
    ) -> OrganismTowardRead? {
        let rows = open(in: ledger)
        let peer = rows.filter { $0.horizon?.peerJobID != nil }.min {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        }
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
    public static func applyingHorizonRefresh(
        signal: SomaticSignal,
        to ledger: OrganismPredictionLedger,
        chemicalState: ChemicalState,
        at now: Date
    ) -> (ledger: OrganismPredictionLedger, chemicalState: ChemicalState) {
        var nextLedger = ledger
        applyHorizonSources(signal: signal, at: now, ledger: &nextLedger)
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

    private static func applyHorizonSources(
        signal: SomaticSignal,
        at now: Date,
        ledger: inout OrganismPredictionLedger
    ) {
        guard case .array(let rawSources)? = signal.metadata[OrganismHorizonRegister.metadataKey] else {
            return
        }
        let observedAt = signal.occurredAt

        let acknowledged = Set(signal.metadata[OrganismHorizonRegister.acknowledgedKey]?.arrayValue?.compactMap(\.stringValue) ?? [])
        for row in OrganismHorizonRegister.settled(in: ledger) where acknowledged.contains(OrganismHorizonRegister.settlementVersion(row)) {
            ledger.predictions.removeValue(forKey: row.id)
        }

        let sources = rawSources.compactMap { raw -> (token: String, source: OrganismHorizonRegister.DatedSource)? in
            guard case .string(let token) = raw,
                  let source = OrganismHorizonRegister.decodeSource(token),
                  source.dueAt.timeIntervalSince(observedAt) <= OrganismHorizonRegister.maximumHorizon else { return nil }
            return (token: token, source: source)
        }.sorted { lhs, rhs in
            let lhsFuture = lhs.source.dueAt > now
            let rhsFuture = rhs.source.dueAt > now
            if lhsFuture != rhsFuture { return lhsFuture }
            if lhs.source.dueAt != rhs.source.dueAt { return lhs.source.dueAt < rhs.source.dueAt }
            return lhs.token < rhs.token
        }
        var seen: Set<String> = []
        var futureSources: [String: OrganismHorizonRegister.DatedSource] = [:]
        for (_, source) in sources {
            let id = OrganismHorizonRegister.rowID(
                sourceKind: source.sourceKind,
                label: source.label,
                dueAt: source.dueAt,
                concern: source.concern
            )
            guard seen.insert(id).inserted else { continue }
            let held = ledger.predictions[id]
            if let held, held.status != .pending || observedAt < held.lastUpdatedAt { continue }
            if source.dueAt > now {
                futureSources[id] = source
            } else if var held {
                held.dueAt = source.dueAt
                held.horizon = source.expectation
                held.lastUpdatedAt = observedAt
                ledger.predictions[id] = held
            }
        }

        var futureDeadlines = futureSources.mapValues(\.dueAt)
        for (id, row) in ledger.predictions
            where row.status == .pending && row.horizon != nil && row.horizon?.peerJobID == nil && row.dueAt > now {
            if futureDeadlines[id] == nil { futureDeadlines[id] = row.dueAt }
        }
        let future = futureDeadlines.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key < rhs.key
        }
        for (id, _) in future.dropFirst(OrganismHorizonRegister.maximumOpen) {
            ledger.predictions.removeValue(forKey: id)
        }
        for (id, _) in future.prefix(OrganismHorizonRegister.maximumOpen) {
            guard let source = futureSources[id] else { continue }
            let horizon = source.expectation
            if var existing = ledger.predictions[id] {
                existing.dueAt = source.dueAt
                existing.horizon = horizon
                existing.confidence = horizonConfidence(for: horizon)
                existing.uncertainty = horizonUncertainty(for: horizon)
                existing.lastUpdatedAt = observedAt
                ledger.predictions[id] = existing
                continue
            }
            ledger.predictions[id] = OrganismPrediction(
                id: id,
                kind: .semanticExpectation,
                sourceOrgan: "\(OrganismHorizonRegister.sourceOrgan).\(horizon.label)",
                createdAt: observedAt,
                dueAt: source.dueAt,
                confidence: horizonConfidence(for: horizon),
                uncertainty: horizonUncertainty(for: horizon),
                lastUpdatedAt: observedAt,
                horizon: horizon
            )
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

    private static func horizonConfidence(for horizon: OrganismHorizonExpectation) -> Double {
        OrganismBodyConfidence.clamp(0.5 + 0.45 * horizon.valence)
    }

    private static func horizonUncertainty(for horizon: OrganismHorizonExpectation) -> Double {
        OrganismBodyConfidence.clamp(0.5 - 0.25 * abs(horizon.valence))
    }
}
