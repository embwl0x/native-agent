import Foundation
import PersistenceCore

// Blueprint: | `CognitiveSubstrate+InnerState.swift` | `CognitiveSubstrate.innerStateReading`: bounded mind/body introspection |


public struct CognitiveInnerStateReading: Sendable, Equatable {

    public enum Detail: String, Sendable, Equatable, CaseIterable {
        case compact
        case full
    }

    public enum Audience: Sendable, Equatable {
        case user
        case peer(String)
        case unresolved
    }

    public enum Availability: Sendable, Equatable {
        case available
        case disabled
        case notRunning
        case bootstrapFailed(String)
    }

    public struct FeltNode: Sendable, Equatable {
        public enum Selection: String, Sendable, Equatable {
            case felt
            case recent
        }

        public let when: Date
        public let subject: String?
        public let valence: Double
        public let arousal: Double
        public let warmth: Double
        public let selection: Selection

        public init(when: Date, subject: String?, valence: Double, arousal: Double,
                    warmth: Double, selection: Selection = .felt) {
            self.selection = selection
            self.when = when
            self.subject = subject.map { String($0.prefix(CognitiveInnerStateReading.careSubjectCharacters)) }
            self.valence = valence.clampedSigned()
            self.arousal = arousal.clamped01()
            self.warmth = warmth.clamped01()
        }
    }

    public struct Expectation: Sendable, Equatable {
        public let label: String
        public let due: Date
        public let valenceSign: Int

        public init(label: String, due: Date, valenceSign: Int) {
            self.label = String(label.prefix(CognitiveInnerStateReading.subjectLabelCharacters))
            self.due = due
            self.valenceSign = valenceSign >= 0 ? 1 : -1
        }
    }

    public struct DreamResidue: Sendable, Equatable {
        public let moodWord: String
        public let date: String

        public init(moodWord: String, date: String) {
            self.moodWord = moodWord
            self.date = date
        }
    }

    public struct Toward: Sendable, Equatable {
        public let label: String
        public let sourceKind: String
        public let valenceSign: Int
        public let due: Date?
        public let peerStartedAt: Date?
        public let isOverdue: Bool

        public init(
            label: String, sourceKind: String, valenceSign: Int, due: Date?, isOverdue: Bool, peerStartedAt: Date? = nil
        ) {
            self.label = String(label.prefix(CognitiveInnerStateReading.subjectLabelCharacters))
            self.sourceKind = sourceKind
            self.valenceSign = valenceSign >= 0 ? 1 : -1
            self.due = due
            self.peerStartedAt = peerStartedAt
            self.isOverdue = isOverdue
        }
    }

    public struct Care: Sendable, Equatable {
        public let id: UUID
        public let about: String
        public let depth: String
        public let with: [String]
        public let felt: String?
        public let charge: Double
        public let open: String?
        public let questions: [CognitiveCare.Question]
        public let stance: String?
        public let because: String?
        public let wouldChangeMind: String?

        public init(id: UUID, about: String, depth: String, with: [String], felt: String?,
                    charge: Double, open: String?, stance: String?, because: String? = nil,
                    wouldChangeMind: String? = nil, questions: [CognitiveCare.Question] = []) {
            self.id = id
            self.about = about
            self.depth = depth
            self.with = with
            self.felt = felt
            self.charge = charge.isFinite ? charge : 0
            self.open = open
            self.questions = questions
            self.stance = stance
            self.because = because
            self.wouldChangeMind = wouldChangeMind
        }
    }


    public static let subjectLabelCharacters = 32
    public static let careSubjectCharacters = 90
    public static let maximumFeltNodes = 12
    public static let strongestFeltNodes = 8
    public static let recentFeltNodes = 4
    public static let maximumExpectations = 5
    public static let compactCares = 8
    public static let maximumGrowthWeekLines = 12
    public static let compactFeltNodes = 4
    public static let compactListItems = 2

    static func trimmedFelt(_ nodes: [FeltNode], cap: Int) -> [FeltNode] {
        guard cap > 0 else { return [] }
        guard nodes.count > cap else { return nodes }
        let strongPool = nodes.filter { $0.selection == .felt }
        let recentPool = nodes.filter { $0.selection == .recent }
        let recentShare = max(1, cap * recentFeltNodes / maximumFeltNodes)
        var recentTake = min(recentPool.count, recentShare)
        let strongTake = min(strongPool.count, cap - recentTake)
        recentTake = min(recentPool.count, cap - strongTake)
        return Array(strongPool.prefix(strongTake)) + Array(recentPool.prefix(recentTake))
    }

    public static let minimumWindowHours: Double = 1
    public static let maximumWindowHours: Double = 168
    public static let defaultWindowHours: Double = 6

    public static let feltEchoInterval: TimeInterval = 30 * 60


    public let generatedAt: Date
    public let windowHours: Double
    public let detail: Detail
    public let availability: Availability
    public var available: Bool { availability == .available }

    public let fingerprint: String?
    public let fingerprintSubject: String?
    public var namedFeeling: CognitiveAffectState.NamedFeeling? = nil
    public var feltHistory: [Double: String] = [:]

    public let moodValence: Double
    public let moodBasis: Int
    public let moodWord: String
    public let chosenRegister: CognitiveChosenRegister?
    public let registerChoices: [CognitiveChosenRegister]
    public let registerChoicesIssue: String?
    public let dispositionValence: Double
    public let dispositionWord: String

    public let feltNodes: [FeltNode]

    public let chemistryWords: [String]

    public let fatigue: Double?
    public let timeOfDayPhase: String?

    public let expectations: [Expectation]
    public let personDayTitle: String?
    public let personDay: [String]
    public let toward: Toward?
    public let dream: DreamResidue?
    public let growthWeek: [String]
    public let cares: [Care]
    public let story: [String]
    public let selfKnowledge: CognitiveSelfKnowledge?
    public let selfKnowledgeIssue: String?
    public let carePeopleIssue: String?

    public init(
        generatedAt: Date,
        windowHours: Double,
        detail: Detail,
        availability: Availability,
        fingerprint: String? = nil,
        fingerprintSubject: String? = nil,
        moodValence: Double = 0,
        moodBasis: Int = 0,
        moodWord: String = "even",
        chosenRegister: CognitiveChosenRegister? = nil,
        registerChoices: [CognitiveChosenRegister] = [],
        registerChoicesIssue: String? = nil,
        dispositionValence: Double = 0,
        dispositionWord: String = "even",
        feltNodes: [FeltNode] = [],
        chemistryWords: [String] = [],
        fatigue: Double? = nil,
        timeOfDayPhase: String? = nil,
        expectations: [Expectation] = [],
        personDayTitle: String? = nil,
        personDay: [String] = [],
        toward: Toward? = nil,
        dream: DreamResidue? = nil,
        growthWeek: [String] = [],
        cares: [Care] = [],
        story: [String] = [],
        selfKnowledge: CognitiveSelfKnowledge? = nil,
        selfKnowledgeIssue: String? = nil,
        carePeopleIssue: String? = nil
    ) {
        self.generatedAt = generatedAt
        self.windowHours = min(
            Self.maximumWindowHours, max(Self.minimumWindowHours, windowHours))
        self.detail = detail
        self.availability = availability
        self.fingerprint = fingerprint
        self.fingerprintSubject = fingerprintSubject.map {
            String($0.prefix(Self.careSubjectCharacters))
        }
        self.moodValence = moodValence.clampedSigned()
        self.moodBasis = max(0, moodBasis)
        self.moodWord = moodWord
        self.chosenRegister = chosenRegister
        self.registerChoices = detail == .full ? Array(registerChoices.prefix(Self.maximumFeltNodes)) : []
        self.registerChoicesIssue = registerChoicesIssue
        self.dispositionValence = dispositionValence.clampedSigned()
        self.dispositionWord = dispositionWord
        let feltCap = detail == .full ? Self.maximumFeltNodes : Self.compactFeltNodes
        self.feltNodes = Self.trimmedFelt(feltNodes, cap: feltCap)
        self.chemistryWords = Array(chemistryWords.prefix(4))
        self.fatigue = fatigue.map { $0.clamped01() }
        self.timeOfDayPhase = timeOfDayPhase.map { String($0.prefix(Self.subjectLabelCharacters)) }
        self.expectations = Array(
            expectations.prefix(detail == .full ? Self.maximumExpectations : Self.compactListItems))
        self.toward = toward
        self.dream = dream
        self.growthWeek = detail == .full ? Array(growthWeek.prefix(Self.maximumGrowthWeekLines)) : []
        self.cares = detail == .full ? cares : Array(cares.prefix(Self.compactCares))
        self.story = detail == .full ? story : []
        self.selfKnowledge = selfKnowledge
        self.selfKnowledgeIssue = selfKnowledgeIssue
        self.carePeopleIssue = carePeopleIssue
        self.personDayTitle = personDayTitle.map { String($0.prefix(160)) }
        self.personDay = personDay.prefix(3).map { String($0.prefix(400)) }
    }
}


public struct CognitiveInnerStateOrganismReads: Sendable {
    public var projection: OrganismReadout?
    public var fatigue: Double?
    public var diurnal: OrganismDiurnalRead?
    public var toward: OrganismTowardRead?
    public var expectations: [CognitiveInnerStateReading.Expectation]
    public var personDayTitle: String?
    public var personDay: [String]

    public init(
        projection: OrganismReadout? = nil,
        fatigue: Double? = nil,
        diurnal: OrganismDiurnalRead? = nil,
        toward: OrganismTowardRead? = nil,
        expectations: [CognitiveInnerStateReading.Expectation] = [],
        personDayTitle: String? = nil,
        personDay: [String] = []
    ) {
        self.projection = projection
        self.fatigue = fatigue
        self.diurnal = diurnal
        self.toward = toward
        self.expectations = expectations
        self.personDayTitle = personDayTitle
        self.personDay = personDay
    }

    public static let none = CognitiveInnerStateOrganismReads()
}


extension CognitiveSubstrate {


    public func moodWarmth() -> Double {
        guard configuration.enabled else { return 0 }
        let now = dependencies.now()
        var copied = field
        let nodes = copied.snapshot(at: now, configuration: configuration)
        let felt = CognitiveInnerStateReading.trimmedFelt(
            innerStateFeltNodes(nodes, among: Array(cares.values), reachable: [],
                                at: now, window: CognitiveInnerStateReading.defaultWindowHours),
            cap: CognitiveInnerStateReading.compactFeltNodes)
        guard !felt.isEmpty else { return 0 }
        return min(1, max(0, felt.reduce(0.0) { $0 + $1.warmth } / Double(felt.count)))
    }

    private func innerStateFeltNodes(
        _ nodes: [CognitiveNode], among cares: [CognitiveCare], reachable: Set<UUID>,
        at now: Date, window: Double
    ) -> [CognitiveInnerStateReading.FeltNode] {
        let windowSeconds = window * 3600
        let feltCandidates = nodes
            .filter { node in
                guard node.turnKind.contributesToLivedState else { return false }
                guard node.kind != .toolObservation else { return false }
                guard !CognitiveMechanicalRowKind.marksMechanicalRow(node.metadata) else {
                    return false
                }
                guard node.feltDirection != nil else { return false }
                let age = now.timeIntervalSince(node.lastActivatedAt)
                return age >= 0 && age <= windowSeconds
            }
            .sorted { lhs, rhs in
                let lv = abs(lhs.emotionalValence), rv = abs(rhs.emotionalValence)
                if lv != rv { return lv > rv }
                if lhs.lastActivatedAt != rhs.lastActivatedAt {
                    return lhs.lastActivatedAt > rhs.lastActivatedAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        let interval = CognitiveInnerStateReading.feltEchoInterval
        let maxCharacters = CognitiveInnerStateReading.subjectLabelCharacters
        var keptAt: [String: [Date]] = [:]
        var ranked: [CognitiveInnerStateReading.FeltNode] = []
        for node in feltCandidates {
            let when = node.lastActivatedAt
            let subject: String?
            let keys: [String]
            if let exchange = Self.feltExchangeCares(for: node, among: cares, at: now) {
                subject = feltCareObjectLabel(exchange.primary, reachable: reachable)
                keys = exchange.ids.map { "care|\($0.uuidString)" }
            } else {
                subject = Self.storedFeltSubjectLabel(for: node, maxCharacters: maxCharacters)
                keys = subject == nil ? [] : ["subject|\(node.subjectReference.stableKey)"]
            }
            guard !keys.contains(where: { key in
                keptAt[key]?.contains { abs($0.timeIntervalSince(when)) <= interval } == true
            }) else { continue }
            for key in keys { keptAt[key, default: []].append(when) }
            ranked.append(CognitiveInnerStateReading.FeltNode(
                when: when, subject: subject, valence: node.emotionalValence,
                arousal: node.emotionalArousal, warmth: node.emotionalWarmth))
        }

        let strongest = ranked.prefix(CognitiveInnerStateReading.strongestFeltNodes)
        let recent = ranked
            .dropFirst(strongest.count)
            .sorted { lhs, rhs in
                if lhs.when != rhs.when { return lhs.when > rhs.when }
                return abs(lhs.valence) > abs(rhs.valence)
            }
            .prefix(CognitiveInnerStateReading.recentFeltNodes)
            .map { node in
                CognitiveInnerStateReading.FeltNode(
                    when: node.when, subject: node.subject, valence: node.valence,
                    arousal: node.arousal, warmth: node.warmth, selection: .recent)
            }
        let felt = Array(strongest) + recent
        return felt
    }

    public func innerStateReading(
        windowHours: Double = CognitiveInnerStateReading.defaultWindowHours,
        detail: CognitiveInnerStateReading.Detail = .compact,
        organism: CognitiveInnerStateOrganismReads = .none,
        request: CognitiveCapsuleRequest = .init(surface: "inner_state", userMessage: "", turnKind: .live),
        audience: CognitiveInnerStateReading.Audience,
        at explicitNow: Date? = nil
    ) async -> CognitiveInnerStateReading {
        let now = explicitNow ?? dependencies.now()
        let window = min(
            CognitiveInnerStateReading.maximumWindowHours,
            max(CognitiveInnerStateReading.minimumWindowHours, windowHours))
        guard configuration.enabled else {
            return .init(generatedAt: now, windowHours: window, detail: detail, availability: .disabled)
        }

        let read = frozenRead(at: now)
        let user = audience == .user
        let peer: String?
        if case .peer(let identity) = audience, read.carePeopleAvailable {
            let person = CognitiveCareProvenance.personKey(identity, aliases: read.carePersonAliases)
            peer = person.isEmpty || CognitiveCareProvenance.independentPersonKey(person) ? nil : person
        } else {
            peer = nil
        }
        let shownDetail: CognitiveInnerStateReading.Detail = user ? detail : .compact
        let frozenDisposition = decayedDispositionValence(at: now, dynamics: read.personalityDynamics)
        let frozenDream = user ? innerStateDreamResidue(at: now) : nil
        let frozenStory = shownDetail == .full ? careStoryLines() : []
        var frozenSelf = user || peer != nil ? selfKnowledge : nil
        if let peer {
            frozenSelf?.traits = []
            frozenSelf?.story = []
            frozenSelf?.people = read.personLines[peer].map { [.init(person: peer, line: $0)] } ?? []
        }
        let frozenSelfIssue = selfKnowledgeReadFailure
        let frozenPeopleIssue = carePeopleReadFailure
        let growthInput = shownDetail == .full ? growthWeekInput(at: now) : nil
        let dyn = read.personalityDynamics
        let mood = read.mood
        let capsuleItems = user ? read.workspace.items.filter { capsuleEligibleWorkspaceNode($0.node) } : []

        var request = request
        request.fromUser = user
        request.speaker = user ? CognitiveCare.ownerKey : peer
        request.organismProjection = organism.projection
        request.toward = user ? organism.toward : nil
        let signals = user ? feltSignalsForCapsule(from: capsuleItems, request: request, frozenRead: read) : nil
        let fingerprintParts = signals.flatMap { Self.feltFingerprint(
            $0, intensityFloor: dyn.feltIntensityFloor) }
        var unshown = read.capsulePresentationState
        let reachableCares = Self.capsuleReachableCares(terms: Self.associationTerms(in: request.userMessage), from: read)
        let line = signals.flatMap { feltFingerprintLine(signals: $0, workspaceItems: capsuleItems,
            reachable: reachableCares, request: request, from: read, turn: nil) }
        let frameWords = feelingFrame(request: request, read: read, reachable: reachableCares, leadWord: line?.leadWord,
            counterWord: line?.counterWord, object: line?.object, presentationState: &unshown, turn: nil).frame.words
        let fingerprint = frameWords.isEmpty ? nil : frameWords.joined(separator: ", ")

        let dominant = Self.feltDominantNode(
            in: feltTintNodes(from: capsuleItems), at: now,
            halfLife: dyn.fingerprintTintHalfLife)
        let reachable = Set(reachableCares.map(\.id))
        let fingerprintSubject = fingerprintParts.flatMap { parts -> String? in
            guard !parts.isNamedLead else { return nil }
            return feltContributingObject(for: dominant, family: parts.family, reachable: reachable,
                from: read, maxCharacters: CognitiveInnerStateReading.subjectLabelCharacters)
        }
        let felt = user ? innerStateFeltNodes(read.snapshot.nodes, among: read.cares, reachable: reachable, at: now, window: window) : []
        let growthLines: [String]
        if let growthInput { growthLines = await growthWeek(input: growthInput).lines }
        else { growthLines = [] }

        var registerChoices: [CognitiveChosenRegister] = []
        var registerChoicesIssue: String?
        if shownDetail == .full {
            if let store, configuration.persistenceEnabled {
                do {
                    registerChoices = try await store.loadRegisterChoices(limit: CognitiveInnerStateReading.maximumFeltNodes)
                        .filter { $0.at <= now && now.timeIntervalSince($0.at) <= window * 3_600 }
                } catch { registerChoicesIssue = "Register choice history could not be read: \(error)" }
            } else { registerChoicesIssue = "Register choice history storage is unavailable." }
        }

        var reading = CognitiveInnerStateReading(
            generatedAt: now,
            windowHours: window,
            detail: shownDetail,
            availability: .available,
            fingerprint: fingerprint,
            fingerprintSubject: fingerprintSubject,
            moodValence: mood.valence,
            moodBasis: mood.basis,
            moodWord: Self.innerStateMoodWord(mood.valence),
            chosenRegister: user ? read.affect.chosenRegister : nil,
            registerChoices: registerChoices,
            registerChoicesIssue: registerChoicesIssue,
            dispositionValence: frozenDisposition,
            dispositionWord: Self.innerStateDispositionWord(frozenDisposition),
            feltNodes: Array(felt),
            chemistryWords: Self.innerStateChemistryWords(organism.projection),
            fatigue: organism.fatigue,
            timeOfDayPhase: Self.innerStateTimeOfDayWord(organism.diurnal),
            expectations: user ? organism.expectations : [],
            personDayTitle: user ? organism.personDayTitle : nil,
            personDay: user ? organism.personDay : [],
            toward: request.toward.map {
                CognitiveInnerStateReading.Toward(
                    label: $0.displayLabel,
                    sourceKind: $0.sourceKind.rawValue,
                    valenceSign: $0.valenceSign,
                    due: $0.dueAt,
                    isOverdue: $0.isOverdue,
                    peerStartedAt: $0.peerStartedAt
                )
            },
            dream: frozenDream,
            growthWeek: growthLines,
            cares: read.cares.filter { care in
                guard care.fadedAt == nil else { return false }
                if user { return true }
                guard let peer else { return false }
                return care.with.allSatisfy { $0 == peer }
            }
                .map { (care: $0, charge: $0.charge(at: now)) }
                .sorted { abs($0.charge) != abs($1.charge) ? abs($0.charge) > abs($1.charge)
                    : $0.care.updatedAt > $1.care.updatedAt }
                .map {
                    CognitiveInnerStateReading.Care(
                        id: $0.care.id, about: $0.care.about, depth: $0.care.depth.rawValue, with: $0.care.with,
                        felt: $0.care.story.last(where: { $0.depthChange == nil })?.felt, charge: $0.charge,
                        open: $0.care.open, stance: $0.care.stance?.text,
                        because: $0.care.stance?.because, wouldChangeMind: $0.care.stance?.wouldChangeMind, questions: $0.care.questions)
                },
            story: frozenStory,
            selfKnowledge: frozenSelf,
            selfKnowledgeIssue: user ? frozenSelfIssue : nil,
            carePeopleIssue: user ? frozenPeopleIssue : nil
        )
        reading.namedFeeling = read.affect.namedFeeling.flatMap { $0.strength >= Self.namedFeelingFloor ? $0 : nil }
        if shownDetail == .full { reading.feltHistory = read.capsulePresentationState.feltHistory }
        return reading
    }


    static func innerStateMoodWord(_ valence: Double) -> String {
        if valence >= moodPhrasingValenceThreshold { return "good" }
        if valence <= -moodPhrasingValenceThreshold { return "heavy" }
        if valence >= moodCongruenceValenceThreshold { return "leaning good" }
        if valence <= -moodCongruenceValenceThreshold { return "low" }
        return "even"
    }

    static func innerStateDispositionWord(_ valence: Double) -> String {
        if valence >= moodCongruenceValenceThreshold { return "settled" }
        if valence <= -moodCongruenceValenceThreshold { return "heavy" }
        return "even"
    }

    static func innerStateChemistryWords(_ projection: OrganismReadout?) -> [String] {
        guard let projection, !projection.isNeutral,
              let raw = projection.bodyLine?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.rangeOfCharacter(from: .decimalDigits) == nil
        else { return [] }
        let body = raw
            .replacingOccurrences(of: #"^-?\s*Body:\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let felt = body.split(separator: ";").first.map(String.init) ?? body
        return felt
            .split(separator: ",")
            .map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: " .;"))
            }
            .filter { !$0.isEmpty }
    }

    static func innerStateTimeOfDayWord(_ diurnal: OrganismDiurnalRead?) -> String? {
        guard let diurnal else { return nil }
        if diurnal.nightliness >= feltLatenessFloor { return "late" }
        if diurnal.nightliness <= 1 - feltLatenessFloor { return "daytime" }
        return "ordinary hours"
    }

    func innerStateDreamResidue(at now: Date) -> CognitiveInnerStateReading.DreamResidue? {
        let tone: Double
        let at: Date
        if let residue = dreamResidue, residue.mintedAt <= now {
            tone = residue.valence
            at = residue.mintedAt
        } else if let transition = dispositionTransitions.last(where: { $0.source.hasPrefix("dream ") && $0.at <= now }) {
            tone = transition.afterContribution - transition.afterDecay
            at = transition.at
        } else {
            return nil
        }
        let word = tone > 0 ? "settled" : tone < 0 ? "heavy" : "even"
        return CognitiveInnerStateReading.DreamResidue(
            moodWord: word, date: at.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
    }
}
