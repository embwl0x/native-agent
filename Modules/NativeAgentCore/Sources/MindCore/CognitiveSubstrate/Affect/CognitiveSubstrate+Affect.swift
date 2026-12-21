import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `CognitiveSubstrate+Affect.swift` | Affect projection and recovery, dream influence on completed replies and the one-hour cooldown on feeling a memory again |

public struct CognitiveRegisterChoice: Codable, Sendable, Equatable {
    public enum Stretch: String, Codable, Sendable { case conversation, until, untilReplaced = "until_replaced", released }
    public let name: String
    public let source: String
    public let stretch: Stretch
    public let until: Date?

    init?(payload: JSONValue) {
        guard let fields = payload.objectValue,
              let name = fields["name"]?.stringValue, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.count <= 80, !name.contains(where: { $0.isNewline }),
              !JSONValueBounding.containsSecretLikeValue(name),
              let source = fields["source"]?.stringValue, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              source.count <= 240,
              let raw = fields["stretch"]?.stringValue, let stretch = Stretch(rawValue: raw) else { return nil }
        let until: Date?
        if stretch == .until {
            guard let value = fields["until"]?.stringValue,
                  let date = ISO8601DateFormatter().date(from: value) else { return nil }
            until = date
        } else {
            guard fields["until"] == nil || fields["until"] == .null else { return nil }
            until = nil
        }
        self.name = name
        self.source = source
        self.stretch = stretch
        self.until = until
    }

    var payload: JSONValue { .object([
        "name": .string(name), "source": .string(source), "stretch": .string(stretch.rawValue),
        "until": until.map { .string($0.ISO8601Format()) } ?? .null,
    ]) }

    public init(from decoder: any Decoder) throws {
        guard let choice = Self(payload: try JSONValue(from: decoder)) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid chosen register"))
        }
        self = choice
    }

    public func encode(to encoder: any Encoder) throws { try payload.encode(to: encoder) }
}

public struct CognitiveChosenRegister: Codable, Sendable, Equatable {
    public let choice: CognitiveRegisterChoice
    public let session: String
    public let moment: String
    public let at: Date

    init(choice: CognitiveRegisterChoice, session: String, moment: String, at: Date) {
        self.choice = choice
        self.session = session
        self.moment = moment
        self.at = at
    }

    init?(payload: JSONValue) {
        guard let fields = payload.objectValue, let rawChoice = fields["choice"],
              let choice = CognitiveRegisterChoice(payload: rawChoice),
              let session = fields["session"]?.stringValue, !session.isEmpty,
              let moment = fields["moment"]?.stringValue, !moment.isEmpty,
              let at = fields["at"]?.numberValue(coercingStrings: false, finiteOnly: true) else { return nil }
        self.init(choice: choice, session: session, moment: moment, at: Date(timeIntervalSince1970: at))
    }

    var payload: JSONValue { .object([
        "choice": choice.payload, "session": .string(session), "moment": .string(moment), "at": .double(at.timeIntervalSince1970),
    ]) }

    public func isActive(in session: String?, at now: Date) -> Bool {
        guard now >= at else { return false }
        switch choice.stretch {
        case .conversation: return session == self.session
        case .until: return choice.until.map { now < $0 } == true
        case .untilReplaced: return true
        case .released: return false
        }
    }

    public init(from decoder: any Decoder) throws {
        guard let chosen = Self(payload: try JSONValue(from: decoder)) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid held register"))
        }
        self = chosen
    }

    public func encode(to encoder: any Encoder) throws { try payload.encode(to: encoder) }
}

extension CognitiveSubstrate {
    func holdRegister(_ choice: CognitiveRegisterChoice?, for event: CognitiveEvent, moment: String) {
        guard let choice, let session = event.sessionId, !session.isEmpty else { return }
        affect.chosenRegister = CognitiveChosenRegister(choice: choice, session: session, moment: moment, at: event.occurredAt)
    }
    public func canonicalAffectProjection(at fixedAt: Date) -> OrganismLifeReading? {
        guard configuration.enabled else { return nil }
        let current = projectedAffect(at: fixedAt)
        var novelty = topicNovelty(at: fixedAt)
        var careTension = 0.0
        var careValence = 0.0
        for care in cares.values where care.fadedAt == nil && care.createdAt <= fixedAt {
            let charge = care.charge(at: fixedAt)
            careValence += charge
            careTension += max(0, -charge)
            if care.origin == .grown, let first = care.story.first {
                let age = max(0, fixedAt.timeIntervalSince(care.createdAt))
                novelty += abs(first.moved) * pow(0.5, age / CognitiveCare.Depth.now.halfLife)
            }
            if care.open != nil {
                for moment in care.story where moment.felt == Self.careTouchFelt && moment.by == .world && moment.at <= fixedAt {
                    novelty += abs(moment.moved) * pow(0.5, fixedAt.timeIntervalSince(moment.at) / CognitiveCare.Depth.now.halfLife)
                }
            }
        }
        return OrganismLifeReading(
            affect: current, novelty: novelty.clamped01(), careTension: careTension.clamped01(),
            careValence: careValence.clampedSigned(), handPain: currentHandPain(at: fixedAt))
    }

    func topicNovelty(at now: Date) -> Double {
        if let cached = cachedTopicNovelty, now >= cached.floorAt {
            guard cached.unfamiliar > 0 else { return 0 }
            let age = max(0, now.timeIntervalSince(cached.incomingAt))
            return (cached.unfamiliar * pow(0.5, age / CognitiveCare.Depth.now.halfLife)).clamped01()
        }
        func terms(_ text: String) -> Set<String> {
            Set(text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        }
        let allNodes = field.peekNodes()
        var floorAt = Date.distantPast
        for node in allNodes where node.lastActivatedAt > floorAt { floorAt = node.lastActivatedAt }
        for care in cares.values {
            let careAt = max(care.createdAt, care.updatedAt)
            if careAt > floorAt { floorAt = careAt }
        }
        let nodes = allNodes.filter {
            $0.turnKind.contributesToLivedState && $0.lastActivatedAt <= now
                && ($0.kind == .conversationFocus || $0.kind == .correction || $0.kind == .care)
        }
        guard let incoming = nodes.filter({ node in
            let kind = node.metadata["eventKind"]?.stringValue.flatMap(CognitiveEventKind.init(rawValue:))
            return (kind == .userMessageReceived || kind == .userCorrection) && node.metadata["sessionId"]?.stringValue != Attention.stream
        }).max(by: { $0.lastActivatedAt < $1.lastActivatedAt }) else {
            if now >= floorAt { cachedTopicNovelty = (floorAt, .distantPast, 0) }
            return 0
        }
        let brought = terms(incoming.summary)
        guard !brought.isEmpty else {
            if now >= floorAt { cachedTopicNovelty = (floorAt, .distantPast, 0) }
            return 0
        }
        var familiar: [String: Double] = [:]
        func remember(_ text: String, at seenAt: Date) {
            let age = max(0, incoming.lastActivatedAt.timeIntervalSince(seenAt))
            let recency = pow(0.5, age / CognitiveCare.Depth.now.halfLife)
            for term in terms(text).intersection(brought) { familiar[term] = max(familiar[term] ?? 0, recency) }
        }
        for node in nodes where node.id != incoming.id && node.lastActivatedAt < incoming.lastActivatedAt {
            remember(node.summary, at: node.lastActivatedAt)
        }
        for care in cares.values where care.fadedAt == nil && care.createdAt < incoming.lastActivatedAt {
            remember(care.about, at: min(care.updatedAt, incoming.lastActivatedAt))
        }
        let unfamiliar = brought.reduce(0.0) { $0 + (1 - (familiar[$1] ?? 0)) } / Double(brought.count)
        if now >= floorAt { cachedTopicNovelty = (floorAt, incoming.lastActivatedAt, unfamiliar) }
        let age = max(0, now.timeIntervalSince(incoming.lastActivatedAt))
        return (unfamiliar * pow(0.5, age / CognitiveCare.Depth.now.halfLife)).clamped01()
    }

    static func plainCause(_ summary: String) -> String {
        guard let open = summary.firstIndex(of: "{") else { return String(summary.prefix(160)) }
        if let object = try? JSONSerialization.jsonObject(with: Data(summary[open...].utf8)) as? [String: Any] {
            for key in ["errorDetail", "detail", "error", "message", "accepted"] {
                if let text = object[key] as? String, !text.isEmpty, !text.contains("{") { return String(text.prefix(160)) }
            }
        }
        return String(summary[..<open].prefix(160)).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ":")))
    }

    private func currentHandPain(at fixedAt: Date) -> [OrganismHandPain] {
        var seen = Set<String>()
        var pain: [OrganismHandPain] = []
        let window = ContinuityField.handPainWindow(at: fixedAt)
        let nodes = field.peekNodes().filter { $0.kind == .toolObservation && $0.turnKind.contributesToLivedState && window.contains($0.lastActivatedAt) }
            .sorted {
                if $0.lastActivatedAt != $1.lastActivatedAt { return $0.lastActivatedAt > $1.lastActivatedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
        for node in nodes {
            guard let raw = node.metadata["eventKind"]?.stringValue,
                  let kind = CognitiveEventKind(rawValue: raw),
                  kind == .toolFailed || kind == .toolSucceeded else { continue }
            let act: String
            let identity: String
            switch node.subjectReference.type {
            case "tool":
                guard let name = node.metadata["toolName"]?.stringValue, !name.isEmpty else { continue }
                act = name
                identity = "tool:" + name
            case "motor_action":
                guard let domain = node.metadata["motorDomain"]?.stringValue, !domain.isEmpty else { continue }
                act = domain
                identity = "motor:" + domain
            default:
                continue
            }
            guard seen.insert(identity).inserted else { continue }
            if kind == .toolFailed {
                pain.append(OrganismHandPain(act: act, cause: Self.plainCause(node.summary)))
            }
        }
        return Array(pain.prefix(2))
    }

    @discardableResult
    func decayAffectInMemory(to now: Date) -> Bool {
        guard configuration.enabled,
              now.timeIntervalSince(affect.updatedAt) > 0 else { return false }
        affect = projectedAffect(at: now)
        return true
    }

    @discardableResult
    func applyAffectFromEvent(
        _ event: CognitiveEvent,
        precomputedAppraisal: AffectAppraisal,
        precomputedWarmthBoost: Double
    ) -> CognitiveAffectState {
        guard configuration.enabled,
              event.turnKind.contributesToLivedState else { return affect }
        guard !event.carriesMeasuredFeltValence else { return affect }
        let now = dependencies.now()
        let dyn = dynamics
        var next = projectedAffect(at: now, dynamics: dyn)
        switch event.kind {
        case .toolFailed, .toolStarted, .toolSucceeded, .toolCancelled, .providerFailure, .providerVitalsShift:
            return affect
        case .organismResolutionFelt:
            break
        case .userCorrection, .userMessageReceived:
            next.socialWarmth = saturatingApproach(next.socialWarmth, precomputedWarmthBoost, floor: -1)
            let appraisal = precomputedAppraisal
            if appraisal.isActive {
                if appraisal.warmth != 0 { next.socialWarmth = saturatingApproach(next.socialWarmth, appraisal.warmth, floor: -1) }
                if appraisal.tension != 0 { next.uncertainty = saturatingApproach(next.uncertainty, appraisal.tension) }
                if appraisal.pressure != 0 { next.taskPressure = saturatingApproach(next.taskPressure, appraisal.pressure) }
                if appraisal.arousal != 0 { next.arousal = saturatingApproach(next.arousal, appraisal.arousal) }
            }
            if let feeling = appraisal.feeling {
                let age = max(0, now.timeIntervalSince(event.occurredAt))
                let strength = feeling.strength * pow(0.5, age / dyn.moodRecencyHalfLife)
                if next.namedFeeling.map({ $0.name == feeling.name || strength >= $0.strength }) ?? true {
                    next.namedFeeling = strength >= CognitiveAffectState.NamedFeeling.retentionFloor
                        ? .init(name: feeling.name, strength: strength, at: event.occurredAt)
                        : nil
                }
            }
        case .assistantTurnCompleted:
            break
        case .appWake:
            next.arousal = saturatingApproach(next.arousal, 0.05)
        case .appSleep:
            next.arousal = saturatingApproach(next.arousal, -0.1)
            next.taskPressure = saturatingApproach(next.taskPressure, -0.1)
        }
        next = refelt(next, for: event, at: now)
        if event.kind == .assistantTurnCompleted {
            next = colored(next, byResidueAt: now)
            consumeDreamResidueTurn(at: now)
        }
        affect = next
        return next
    }


    static let refeelNudge = 0.08
    static let refeelRefractory: TimeInterval = 60 * 60
    static let refeelValenceFloor = 0.12
    static let refeelNodesPerTurn = 2

    private func refelt(
        _ state: CognitiveAffectState,
        for event: CognitiveEvent,
        at now: Date
    ) -> CognitiveAffectState {
        let servedIDs = Self.memoryRecordIDs(fromEventMetadata: event.metadata)
        guard !servedIDs.isEmpty else { return state }
        let served = Set(servedIDs)
        var next = state
        var applied = 0
        for node in field.peekNodes()
            .sorted(by: { $0.lastActivatedAt > $1.lastActivatedAt }) {
            guard applied < Self.refeelNodesPerTurn else { break }
            guard abs(node.emotionalValence) >= Self.refeelValenceFloor else { continue }
            let ids = Self.memoryRecordIDs(from: node)
            guard !ids.isEmpty,
                  ids.contains(where: { served.contains($0) })
            else { continue }
            let servedHere = ids.filter { served.contains($0) }
            if let last = lastRefeltAt[node.id], Self.refeelActive(last, at: now) { continue }
            if servedHere.contains(where: {
                guard let last = lastRefeltRecordAt[$0] else { return false }
                return Self.refeelActive(last, at: now)
            }) { continue }
            lastRefeltAt[node.id] = now
            for id in servedHere { lastRefeltRecordAt[id] = now }
            applied += 1
            let pull = Self.refeelNudge * node.emotionalValence.clampedSigned()
            if pull > 0 {
                next.socialWarmth = saturatingApproach(next.socialWarmth, pull * node.emotionalWarmth, floor: -1)
                next.uncertainty = saturatingApproach(next.uncertainty, -pull * 0.5)
            } else {
                next.uncertainty = saturatingApproach(next.uncertainty, -pull * 0.6)
                next.arousal = saturatingApproach(next.arousal, -pull * 0.5)
            }
        }
        if applied > 0, lastRefeltAt.count > 64 || lastRefeltRecordAt.count > 64 { pruneRefeelLedger(at: now) }
        return next
    }

    static func refeelActive(_ date: Date, at now: Date) -> Bool {
        (0..<refeelRefractory).contains(now.timeIntervalSince(date))
    }

    private func pruneRefeelLedger(at now: Date) {
        lastRefeltRecordAt = lastRefeltRecordAt.filter { Self.refeelActive($0.value, at: now) }
        lastRefeltAt = lastRefeltAt.filter { Self.refeelActive($0.value, at: now) }
    }

    func removeForgottenRefeelEntries(_ forgotten: Set<String>) -> Bool {
        let count = lastRefeltRecordAt.count + lastRefeltAt.count
        for id in forgotten { lastRefeltRecordAt.removeValue(forKey: id) }
        if !lastRefeltAt.isEmpty {
            let retained = Set(field.peekNodes().map(\.id))
            lastRefeltAt = lastRefeltAt.filter { retained.contains($0.key) }
        }
        return count != lastRefeltRecordAt.count + lastRefeltAt.count
    }

    static func memoryRecordIDs(fromEventMetadata metadata: [String: JSONValue]) -> [String] {
        var ids: [String] = []
        if case .array(let values)? = metadata["memoryRecordIds"] {
            for value in values {
                if case .string(let id) = value {
                    let trimmed = MemoryStorage.contextRecordID(id)
                    if !trimmed.isEmpty { ids.append(trimmed) }
                }
            }
        }
        if case .string(let id)? = metadata["memoryRecordId"] {
            let trimmed = MemoryStorage.contextRecordID(id)
            if !trimmed.isEmpty { ids.append(trimmed) }
        }
        var seen: Set<String> = []
        return ids.filter { seen.insert($0).inserted }
    }

    private func colored(_ state: CognitiveAffectState, byResidueAt now: Date) -> CognitiveAffectState {
        let lean = dreamResidueLean(at: now)
        guard lean != 0 else { return state }
        var next = state
        if lean > 0 {
            next.socialWarmth = saturatingApproach(next.socialWarmth, lean, floor: -1)
            next.uncertainty = saturatingApproach(next.uncertainty, -lean * 0.5)
        } else {
            next.uncertainty = saturatingApproach(next.uncertainty, -lean)
            next.taskPressure = saturatingApproach(next.taskPressure, -lean * 0.5)
        }
        return next
    }

    func emotionTag(
        for event: CognitiveEvent,
        affect: CognitiveAffectState,
        semantic: SemanticAppraisal,
        precomputedAppraisal appraisal: AffectAppraisal
    ) -> (valence: Double, arousal: Double, warmth: Double) {
        switch event.kind {
        case .toolStarted, .toolSucceeded, .toolFailed, .toolCancelled, .providerFailure, .providerVitalsShift:
            return (0, 0, 0)
        default:
            break
        }
        if event.carriesMeasuredFeltValence {
            let felt = min(0.7, max(-0.7, event.metadata["feltValence"]?.doubleValue ?? 0))
            let feltArousal = (event.metadata["feltArousal"]?.doubleValue ?? 0.2).clamped01()
            return (valence: felt, arousal: feltArousal, warmth: (affect.socialWarmth).clamped01())
        }
        let affectTerm = affect.socialWarmth
            - 0.5 * affect.uncertainty
            - 0.3 * affect.taskPressure
        let meaning = event.kind == .assistantTurnCompleted ? 0
            : meaningWeightedOutcomeBase(for: event, appraisal: semantic) + semanticValenceTerm(semantic) + appraisal.valence
        let dampedAffectTerm = (affectTerm < 0 && meaning > 0)
            ? affectTerm * (1 - min(0.5, meaning * 1.4))
            : affectTerm
        var pierced = dampedAffectTerm + meaning
        if appraisal.affection {
            pierced = max(pierced, -0.12 * appraisal.affectionWeight.clamped01())
        }
        return (
            valence: (pierced).clampedSigned(),
            arousal: (affect.arousal).clamped01(),
            warmth: (affect.socialWarmth).clamped01()
        )
    }

    func restoreAffect(from payloads: [JSONValue], at now: Date) {
        guard case .object(let object)? = payloads.first,
              let updatedAt = dateValue(object["updatedAt"]) else { return }
        affect = CognitiveAffectState(
            arousal: object["arousal"]?.numberValue(coercingStrings: false, finiteOnly: false) ?? 0,
            uncertainty: object["uncertainty"]?.numberValue(coercingStrings: false, finiteOnly: false) ?? 0,
            taskPressure: object["taskPressure"]?.numberValue(coercingStrings: false, finiteOnly: false) ?? 0,
            socialWarmth: object["socialWarmth"]?.numberValue(coercingStrings: false, finiteOnly: false) ?? 0,
            updatedAt: updatedAt,
            lived: object["lived"]?.stringValue.flatMap(UInt64.init)
                ?? UInt64(max(0, object["lived"]?.integerValue.flatMap(Int.init(exactly:)) ?? 0)),
            chosenRegister: object["chosenRegister"].flatMap(CognitiveChosenRegister.init(payload:)),
            namedFeeling: object["namedFeeling"].flatMap(CognitiveAffectState.NamedFeeling.init(payload:))
        )
        if let reactions = object["foldedReactions"]?.objectValue {
            var restored: [UInt64: [String: JSONValue]] = [:]
            for (key, value) in reactions {
                if let seq = UInt64(key), let reaction = value.objectValue { restored[seq] = reaction }
            }
            affect.foldedReactions = restored
        }
        lastUserPresenceAt = dateValue(object["lastUserPresenceAt"])
        lastWarmPresenceAt = dateValue(object["lastWarmPresenceAt"])
        lastRefeltAt.removeAll(keepingCapacity: true)
        for (key, value) in object["refeltNodes"]?.objectValue ?? [:] {
            if let node = UUID(uuidString: key), let date = dateValue(value) { lastRefeltAt[node] = date }
        }
        lastRefeltRecordAt = (object["refeltRecords"]?.objectValue ?? [:]).compactMapValues { dateValue($0) }
        pruneRefeelLedger(at: now)
    }

    private func affectRecoveryDelays(
        from start: Date, quietFrom quietStart: Date, to now: Date, floor: Double
    ) -> (base: TimeInterval, quiet: TimeInterval) {
        guard now > start else { return (0, 0) }
        let halfLife: TimeInterval = 4 * 3_600
        let fadeRate = log(2.0) / halfLife
        let maximumSlowdown = 0.25
        var movements: [(careID: UUID, at: Date, moved: Double)] = []
        for care in cares.values where care.fadedAt == nil && care.mergedInto == nil {
            for moment in care.story where moment.at < now && (moment.moved <= -floor || moment.moved > 0)
                && Self.feltOwnMovement(moment) {
                movements.append((care.id, moment.at, moment.moved))
            }
        }
        movements.sort {
            if $0.at != $1.at { return $0.at < $1.at }
            return $0.moved > 0 && $1.moved < 0
        }

        func floorDate(for magnitude: Double, at: Date) -> Date {
            at.addingTimeInterval((log(magnitude) - log(floor)) / fadeRate)
        }
        func magnitude(at time: Date, floorAt: Date) -> Double {
            floor * exp(fadeRate * floorAt.timeIntervalSince(time))
        }

        var hurts: [(careID: UUID, floorAt: Date)] = []
        var anchor = movements.first?.at ?? now
        var baseDelay = 0.0
        var quietDelay = 0.0
        func integrate(until end: Date) {
            anchor = max(anchor, min(start, end))
            while anchor < end {
                hurts.removeAll { $0.floorAt <= anchor }
                guard hurts.count > 1 else { break }
                var boundary = end
                var total = 0.0
                var strongest = 0.0
                for hurt in hurts {
                    let strength = magnitude(at: anchor, floorAt: hurt.floorAt)
                    total += strength
                    strongest = max(strongest, strength)
                    boundary = min(boundary, hurt.floorAt)
                }
                let strain = total - strongest
                let endWeight = log1p(strain * exp(-fadeRate * boundary.timeIntervalSince(anchor)))
                func delay(from beginning: Date) -> TimeInterval {
                    let offset = beginning.timeIntervalSince(anchor)
                    let startWeight = log1p(strain * exp(-fadeRate * offset))
                    return (maximumSlowdown / fadeRate) * (startWeight - endWeight)
                }
                baseDelay += delay(from: anchor)
                if quietStart < boundary { quietDelay += delay(from: max(anchor, quietStart)) }
                anchor = boundary
            }
            anchor = end
        }

        for (careID, at, moved) in movements {
            integrate(until: at)
            hurts.removeAll { $0.floorAt < at }
            if moved < 0 {
                hurts.append((careID, floorDate(for: -moved, at: at)))
                continue
            }
            var glad = moved
            hurts = hurts.compactMap { hurt in
                guard hurt.careID == careID, glad > 0 else { return hurt }
                let remaining = magnitude(at: at, floorAt: hurt.floorAt) - glad
                glad = max(0, -remaining)
                return remaining >= floor ? (careID, floorDate(for: remaining, at: at)) : nil
            }
        }
        integrate(until: now)
        return (baseDelay, quietDelay)
    }

    private func decayedAffect(
        _ state: CognitiveAffectState,
        to now: Date,
        recoveryDelay: TimeInterval,
        dynamics dyn: PersonalityDynamicsConfiguration
    ) -> CognitiveAffectState {
        let elapsed = max(0, now.timeIntervalSince(state.updatedAt))
        guard elapsed > 0 else {
            var carried = state
            carried.updatedAt = now
            return carried
        }
        func decay(_ halfLife: TimeInterval, delay: TimeInterval = 0) -> Double {
            pow(0.5, (elapsed - delay) / halfLife)
        }
        var decayed = CognitiveAffectState(
            arousal: state.arousal * decay(dyn.arousalHalfLife),
            uncertainty: state.uncertainty * decay(dyn.uncertaintyHalfLife, delay: recoveryDelay),
            taskPressure: state.taskPressure * decay(dyn.taskPressureHalfLife, delay: recoveryDelay),
            socialWarmth: state.socialWarmth * decay(dyn.socialWarmthHalfLife),
            updatedAt: now,
            lived: state.lived,
            chosenRegister: state.chosenRegister,
            namedFeeling: state.namedFeeling.flatMap { feeling in
                var decayed = feeling
                decayed.strength *= decay(dyn.moodRecencyHalfLife)
                return decayed.strength >= CognitiveAffectState.NamedFeeling.retentionFloor ? decayed : nil
            }
        )
        decayed.foldedReactions = state.foldedReactions
        return decayed
    }

    private func saturatingApproach(_ value: Double, _ delta: Double, floor: Double = 0) -> Double {
        let v = min(1, max(floor, value))
        let headroom = delta >= 0 ? 1 - v : v - floor
        return min(1, max(floor, v + delta * headroom))
    }

    private static let ambientPresenceGap: TimeInterval = 30 * 60
    private static let ambientQuietCalmingHalfLife: TimeInterval =
        (5 * 60) * log(0.5) / log(0.95)

    func projectedAffect(
        at now: Date,
        dynamics capturedDynamics: PersonalityDynamicsConfiguration? = nil
    ) -> CognitiveAffectState {
        guard configuration.enabled else { return affect }
        let source = affect
        let dyn = capturedDynamics ?? dynamics
        let quietBoundary = lastUserPresenceAt?.addingTimeInterval(Self.ambientPresenceGap)
        let quietAnchor = max(source.updatedAt, quietBoundary ?? now)
        let recoveryDelay = affectRecoveryDelays(
            from: source.updatedAt, quietFrom: quietAnchor, to: now, floor: dyn.feltAmbivalenceNodeFloor)
        var next = decayedAffect(source, to: now, recoveryDelay: recoveryDelay.base, dynamics: dyn)
        guard let quietBoundary, now >= quietBoundary else { return next }
        let quietElapsed = max(0, now.timeIntervalSince(quietAnchor))
        if quietElapsed > 0 {
            let calmFactor = pow(0.5, (quietElapsed - recoveryDelay.quiet) / Self.ambientQuietCalmingHalfLife)
            next.taskPressure *= calmFactor
            next.uncertainty *= calmFactor
        }

        next.updatedAt = now
        return next
    }

}
