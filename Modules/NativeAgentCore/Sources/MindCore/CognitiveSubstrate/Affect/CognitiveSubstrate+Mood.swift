import NativeAgentShared

import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `CognitiveSubstrate+Mood.swift` | `CognitiveSubstrate` mood: read-time emotional-tag integration, disposition, congruence, felt-day summaries |

struct CognitiveDisposition: Sendable, Equatable {
    var valence: Double
    var updatedAt: Date

    init(valence: Double = 0, updatedAt: Date = .distantPast) {
        self.valence = valence
        self.updatedAt = updatedAt
    }
}

public struct CognitiveMoodReading: Sendable, Equatable {
    public var valence: Double
    public var basis: Int

    public init(valence: Double, basis: Int) {
        self.valence = valence
        self.basis = basis
    }
}

extension CognitiveSubstrate {

    static let moodActivationWindow: TimeInterval = 24 * 60 * 60
    static let moodTagBlendWeight: Double = 0.6
    static let moodAffectBlendWeight: Double = 0.4


    static let dispositionMoodWeight = 0.15
    static let moodCongruenceWeight: Double = 0.08
    static let moodCongruenceValenceThreshold: Double = 0.15
    static let moodCongruenceReasonThreshold: Double = 0.04

    static let moodPhrasingValenceThreshold: Double = 0.3

    static let feltDaySummaryMaxNodes: Int = 4
    static let feltDaySummaryMaxCharacters: Int = 600
    static let feltDaySummaryNodeSignalCharacters: Int = 90
    static let feltDaySummaryMomentSeparation: TimeInterval = 15 * 60
    func feltDayNodes(at now: Date) -> [CognitiveNode] {
        field.peekNodes().filter { node in
            guard node.feltDirection != nil else { return false }
            let age = now.timeIntervalSince(node.lastActivatedAt)
            return age >= 0 && age <= Self.moodActivationWindow
        }
    }

    func derivedMood(
        at now: Date,
        dynamics capturedDynamics: PersonalityDynamicsConfiguration? = nil,
        affect capturedAffect: CognitiveAffectState? = nil
    ) -> CognitiveMoodReading {
        guard configuration.enabled else {
            return CognitiveMoodReading(valence: 0, basis: 0)
        }

        let dyn = capturedDynamics ?? dynamics
        let currentAffect = capturedAffect ?? projectedAffect(at: now, dynamics: dyn)
        let affectProxy = (
            currentAffect.socialWarmth
                - 0.5 * currentAffect.uncertainty
                - 0.3 * currentAffect.taskPressure
        ).clampedSigned()

        var weightedSum = 0.0
        var weightTotal = 0.0
        var basis = 0
        for node in feltDayNodes(at: now) {
            let age = now.timeIntervalSince(node.lastActivatedAt)
            let weight = pow(0.5, age / dyn.moodRecencyHalfLife)
            weightedSum += weight * node.emotionalValence
            weightTotal += weight
            basis += 1
        }

        let undertone = Self.dispositionMoodWeight * decayedDispositionValence(at: now, dynamics: dyn)

        guard basis > 0, weightTotal > 0 else {
            return CognitiveMoodReading(valence: (affectProxy + undertone).clampedSigned(), basis: 0)
        }
        let tagIntegral = weightedSum / weightTotal
        let blended = Self.moodTagBlendWeight * tagIntegral + Self.moodAffectBlendWeight * affectProxy
        return CognitiveMoodReading(valence: (blended + undertone).clampedSigned(), basis: basis)
    }


    func decayedDispositionValence(
        at now: Date,
        dynamics capturedDynamics: PersonalityDynamicsConfiguration? = nil
    ) -> Double {
        let elapsed = max(0, now.timeIntervalSince(disposition.updatedAt))
        guard elapsed > 0 else { return disposition.valence }
        return disposition.valence * pow(0.5, elapsed / (capturedDynamics ?? dynamics).dispositionHalfLife)
    }

    static let dispositionHomeostasis = 0.12

    static let maximumDispositionTransitions = 28

    @discardableResult
    func integrateDisposition(
        tone: Double,
        at now: Date,
        dreamNight: String? = nil,
        weight: Double = 1,
        epoch: UInt64,
        source: String = "experience"
    ) async throws -> Bool {
        try requireMindEpoch(epoch)
        guard configuration.enabled, tone != 0, weight > 0 else { return true }
        let previousDisposition = disposition
        beginMaintenanceTransition()
        defer { endMaintenanceTransition() }
        let previousUndo = dispositionUndo
        let previousDreamNights = dreamDispositionNights
        let previousTransitions = dispositionTransitions
        nudgeDisposition(tone: tone, at: now, dreamNight: dreamNight, weight: weight, source: source)
        dirtyRevision &+= 1
        let written = disposition
        do {
            let at = dependencies.now()
            try await persistArtifactTransition(epoch: epoch, artifacts: dispositionArtifacts(at: at), at: at)
            try requireMindEpoch(epoch)
            return true
        } catch {
            try requireMindEpoch(epoch)
            guard disposition == written else { return false }
            disposition = previousDisposition
            dispositionUndo = previousUndo
            dreamDispositionNights = previousDreamNights
            dispositionTransitions = previousTransitions
            if error is CognitiveWriteDiscarded { throw error }
            return false
        }
    }

    func nudgeDisposition(tone: Double, at now: Date, dreamNight: String? = nil, weight: Double, source: String) {
        let previous = disposition
        integrateDispositionInMemory(tone: tone, at: now, dreamNight: dreamNight, weight: weight, source: source)
        dispositionUndo = .init(key: "disposition", what: TextClipping.prefixOrWhole("undertone nudge: \(source)", maxCharacters: 160),
            previous: .object(["valence": .double(previous.valence), "updatedAt": .double(previous.updatedAt.timeIntervalSince1970)]),
            stamp: Self.undoStamp(disposition), at: dependencies.now())
    }

    func integrateDispositionInMemory(
        tone: Double, at now: Date, dreamNight: String? = nil, weight: Double = 1, source: String
    ) {
        let previousDisposition = disposition
        let decayed = decayedDispositionValence(at: now)
        let cap = dynamics.dispositionValenceCap
        let relaxed = decayed * (1 - Self.dispositionHomeostasis * weight)
        let alongNudge = tone > 0 ? relaxed : -relaxed
        let headroom = cap > 0 ? min(1, max(0, 1 - max(0, alongNudge) / cap)) : 0
        let next = min(cap, max(-cap, relaxed + tone * dynamics.dispositionNudgeMagnitude * headroom * weight))
        disposition = CognitiveDisposition(valence: next, updatedAt: now)
        dispositionTransitions.append(CognitiveDispositionTransition(
            before: previousDisposition.valence,
            afterDecay: relaxed,
            afterContribution: next,
            at: now,
            source: TextClipping.prefixOrWhole(source, maxCharacters: 60)))
        if dispositionTransitions.count > Self.maximumDispositionTransitions {
            dispositionTransitions.removeFirst(
                dispositionTransitions.count - Self.maximumDispositionTransitions)
        }
        if let dreamNight { dreamDispositionNights.insert(dreamNight) }
    }

    struct ResolutionPatternHit: Sendable, Equatable {
        let claimKey: String
        let tone: Double
    }

    static func resolutionPatternDayKey(at now: Date) -> String {
        unsafe String(format: "%.0f", (now.timeIntervalSince1970 / 86_400).rounded(.towardZero) + 0)
    }

    func resolutionPatternHit(at now: Date, newerThan previousTick: Date?) -> ResolutionPatternHit? {
        let window: TimeInterval = 48 * 3600
        var disappointments: [String: Int] = [:]
        var reliefs: [String: Int] = [:]
        var disappointmentGrew: Set<String> = []
        var reliefGrew: Set<String> = []
        for node in field.peekNodes() where node.kind == .feltResolution {
            guard now.timeIntervalSince(node.createdAt) <= window,
                  now.timeIntervalSince(node.createdAt) >= 0 else { continue }
            let path = node.subjectReference.label ?? node.subjectReference.id
            let isNew = previousTick.map { node.createdAt > $0 } ?? true
            if case .string(let kind)? = node.metadata["resolutionKind"] {
                if kind == "disappointment" {
                    disappointments[path, default: 0] += 1
                    if isNew { disappointmentGrew.insert(path) }
                } else if kind == "relief" {
                    reliefs[path, default: 0] += 1
                    if isNew { reliefGrew.insert(path) }
                }
            }
        }
        if let path = disappointments.keys.sorted().first(where: {
            (disappointments[$0] ?? 0) >= 3 && disappointmentGrew.contains($0)
        }) {
            return ResolutionPatternHit(claimKey: "\(path)|disappointment", tone: -0.625)
        }
        if let path = reliefs.keys.sorted().first(where: {
            (reliefs[$0] ?? 0) >= 3 && reliefGrew.contains($0)
        }) {
            return ResolutionPatternHit(claimKey: "\(path)|relief", tone: 0.375)
        }
        return nil
    }

    func restoreDisposition(from payloads: [JSONValue]) {
        disposition = CognitiveDisposition()
        resolutionPatternNudgeDay = [:]
        dreamDispositionNights = []
        dispositionTransitions = []
        reflectionDispositionClaims = []
        guard case .object(let object)? = payloads.first,
              let updatedAt = dateValue(object["updatedAt"]),
              let valence = object["valence"]?.numberValue(coercingStrings: false, finiteOnly: false) else { return }
        let cap = dynamics.dispositionValenceCap
        disposition = CognitiveDisposition(
            valence: min(cap, max(-cap, valence)),
            updatedAt: updatedAt
        )
        if case .array(let ids)? = object["reflectionClaims"] {
            reflectionDispositionClaims = Set(ids.compactMap { $0.stringValue.flatMap(UUID.init(uuidString:)) })
        }
        if case .object(let claims)? = object["patternNudgeDays"] {
            var restored: [String: String] = [:]
            for (key, value) in claims {
                if case .string(let day) = value { restored[key] = day }
            }
            resolutionPatternNudgeDay = restored
        }
        if case .array(let nights)? = object["dreamNights"] {
            dreamDispositionNights = Set(nights.compactMap(\.stringValue))
        }
        if case .array(let rows)? = object["transitions"] {
            var restored: [CognitiveDispositionTransition] = []
            for row in rows {
                guard case .object(let fields) = row,
                      let before = fields["before"]?.numberValue(coercingStrings: false, finiteOnly: false),
                      let afterDecay = fields["afterDecay"]?.numberValue(coercingStrings: false, finiteOnly: false),
                      let afterContribution = fields["afterContribution"]?.numberValue(coercingStrings: false, finiteOnly: false),
                      let at = dateValue(fields["at"]) else { continue }
                restored.append(CognitiveDispositionTransition(
                    before: before,
                    afterDecay: afterDecay,
                    afterContribution: afterContribution,
                    at: at,
                    source: fields["source"]?.stringValue ?? "experience"))
            }
            dispositionTransitions = Array(restored.suffix(Self.maximumDispositionTransitions))
        }
    }

    func dispositionArtifactPayload() -> JSONValue {
        var object: [String: JSONValue] = [
            "valence": .double(disposition.valence),
            "updatedAt": .double(disposition.updatedAt.timeIntervalSince1970),
        ]
        if !resolutionPatternNudgeDay.isEmpty {
            object["patternNudgeDays"] = .object(resolutionPatternNudgeDay.mapValues { .string($0) })
        }
        object["reflectionClaims"] = .array(reflectionDispositionClaims.map(\.uuidString).sorted().map(JSONValue.string))
        object["dreamNights"] = .array(dreamDispositionNights.sorted().map(JSONValue.string))
        if !dispositionTransitions.isEmpty {
            object["transitions"] = .array(dispositionTransitions.map { $0.toJSON() })
        }
        return .object(object)
    }

    static func feltDayStronger(_ lhs: CognitiveNode, _ rhs: CognitiveNode) -> Bool {
        let lv = abs(lhs.emotionalValence), rv = abs(rhs.emotionalValence)
        if lv != rv { return lv > rv }
        if lhs.emotionalArousal != rhs.emotionalArousal {
            return lhs.emotionalArousal > rhs.emotionalArousal
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    func moodCongruence(for node: CognitiveNode, mood: CognitiveMoodReading) -> Double {
        guard abs(mood.valence) >= Self.moodCongruenceValenceThreshold else { return 0 }
        guard node.feltDirection != nil else { return 0 }
        guard node.emotionalValence * mood.valence > 0 else { return 0 }
        let closeness = 1 - abs(node.emotionalValence - mood.valence) / 2
        return Self.moodCongruenceWeight * closeness
    }

    public func feltDaySummary(
        at now: Date, redacting: @Sendable (String) -> String = TurnSecretRedactor.redactText
    ) async -> (text: String, studioEntryIDs: [String])? {
        guard configuration.enabled else { return nil }

        let felt = feltDayNodes(at: now)
        guard !felt.isEmpty else { return nil }

        let mood = derivedMood(at: now)
        var lines: [String] = [feltMoodBandLine(mood: mood, feltCount: felt.count)]

        let nameable = felt.filter { node in
            guard node.turnKind == .live else { return false }
            if node.kind == .conversationFocus || node.kind == .correction { return true }
            return node.subjectReference.studioEntryID != nil
        }

        var seenSignals = Set<String>()
        var ranked: [(node: CognitiveNode, line: String, citationID: String?)] = nameable.sorted(by: Self.feltDayStronger).compactMap { node in
            guard let word = node.feltDirection?.rawValue else { return nil }
            let signal: String
            var citationID: String?
            if let entryID = node.subjectReference.studioEntryID {
                if entryID.count <= CognitiveSubjectReference.studioEntryCitationLimit, redacting(entryID) == entryID {
                    citationID = entryID
                }
                guard let details = feltStudioEntrySignal(
                    title: redacting(node.subjectReference.label ?? ""), entryID: citationID) else { return nil }
                signal = details
            } else {
                signal = capsuleSignalText(redacting(node.summary), maxCharacters: Self.feltDaySummaryNodeSignalCharacters)
                guard isUsefulCapsuleSignalText(signal) else { return nil }
            }
            guard seenSignals.insert(signal).inserted else { return nil }
            return (node, "- \(word) — \(signal)", citationID)
        }

        var chosenTimes: [Date] = []
        var chosenCitationIDs: [String?] = []
        while chosenTimes.count < Self.feltDaySummaryMaxNodes, let strongest = ranked.first?.node {
            let equallyStrong = ranked.prefix { candidate in
                abs(candidate.node.emotionalValence) == abs(strongest.emotionalValence)
                    && candidate.node.emotionalArousal == strongest.emotionalArousal
            }
            let separated = equallyStrong.firstIndex { candidate in
                chosenTimes.allSatisfy { abs(candidate.node.createdAt.timeIntervalSince($0)) >= Self.feltDaySummaryMomentSeparation }
            }
            let chosen = ranked.remove(at: separated ?? ranked.startIndex)
            chosenTimes.append(chosen.node.createdAt)
            chosenCitationIDs.append(chosen.citationID)
            lines.append(chosen.line)
        }

        let text = String(redacting(lines.joined(separator: "\n")).prefix(Self.feltDaySummaryMaxCharacters))
        let renderedMoments = text.components(separatedBy: "\n").dropFirst()
        var seenCitations = Set<String>()
        let studioEntryIDs = zip(chosenCitationIDs, renderedMoments).compactMap { entryID, line -> String? in
            guard let entryID, line.hasSuffix("(studio entry \(entryID))"),
                  seenCitations.insert(entryID).inserted else { return nil }
            return entryID
        }
        return (text, studioEntryIDs)
    }

    private func feltStudioEntrySignal(title: String, entryID: String?) -> String? {
        var details: [String] = []
        let signal = capsuleSignalText(title, maxCharacters: Self.feltDaySummaryNodeSignalCharacters)
        if isUsefulCapsuleSignalText(signal) { details.append(signal) }
        if let entryID {
            details.append("(studio entry \(entryID))")
        }
        return details.isEmpty ? nil : details.joined(separator: " ")
    }

    private func feltMoodBandLine(mood: CognitiveMoodReading, feltCount: Int) -> String {
        let band: String
        if mood.valence >= Self.moodPhrasingValenceThreshold {
            band = "the day has a good feel"
        } else if mood.valence <= -Self.moodPhrasingValenceThreshold {
            band = "the day's been heavy"
        } else if mood.valence >= Self.moodCongruenceValenceThreshold {
            band = "the day leans gently good"
        } else if mood.valence <= -Self.moodCongruenceValenceThreshold {
            band = "a low, tender undertone to the day"
        } else {
            band = "the day sits about even"
        }
        let moments = feltCount == 1 ? "1 felt moment" : "\(feltCount) felt moments"
        return "\(band) — from \(moments)."
    }
}
