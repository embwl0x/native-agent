import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `ContextCorrectionScope.swift` | `ContextCorrectionScope`: canonical scope gates and the standing agreements a scope admits, never authority |

public enum ContextCorrectionScope {
    public static let entityKind = "context_topic"
    public static let relationshipEntityKind = "kg_entity"
    public static let studioEntityKind = "studio_work"
    static let standingMemoryKinds: Set<String> = ["preference", "instruction"]

    static func isStandingAgreement(_ atom: ContextAtomDraft) -> Bool {
        switch atom.kind {
        case .correction: atom.authority == .explicitCorrection
        case .memory: atom.entities.contains { $0.kind == "memory_record" && standingMemoryKinds.contains($0.label.lowercased()) }
        default: false
        }
    }

    static func scopingEntityKind(for kind: ContextAtomKind) -> String? {
        switch kind {
        case .correction: entityKind
        case .relationship: relationshipEntityKind
        default: nil
        }
    }

    static func scopingEntityKind(for atom: ContextAtomDraft) -> String? {
        if let byKind = scopingEntityKind(for: atom.kind) { return byKind }
        if atom.entities.contains(where: { $0.kind == entityKind }) { return entityKind }
        return atom.entities.contains { $0.kind == studioEntityKind } ? studioEntityKind : nil
    }

    public static let engineeringEntityKinds: Set<String> = [
        "desk_handle", "project",
    ]

    public static let engineeringTitleEntityKinds: Set<String> = [
        "desk_handle",
    ]

    public struct TurnScope: Sendable {
        let haystacks: [[String]]
        let subjectWords: [String]
        let isPersonal: Bool
        let isTaste: Bool
        let plainReadings: [[Float]]
        let fingerprint: String?
        let floor: Double?

        public init(message: String, recentTurns: [String], subjectEntities: Set<ContextEntity> = [],
                    plainReadings: [[Float]] = [], fingerprint: String? = nil, model: String? = nil) {
            let messageWords = ContextCorrectionScope.words(message)
            var haystacks = [messageWords]
            if ContextCorrectionScope.isReferentialFollowup(tokens: messageWords) {
                for turn in recentTurns.suffix(2) {
                    haystacks.append(ContextCorrectionScope.words(turn))
                }
            }
            self.haystacks = haystacks
            let subjectText = subjectEntities.flatMap { [$0.label, $0.id] }.joined(separator: "\n")
            self.subjectWords = ContextCorrectionScope.words(subjectText)
            self.isPersonal = ContextCorrectionScope.isPersonalTask(tokens: messageWords)
            self.isTaste = ContextCorrectionScope.isTasteJudgmentTask(tokens: messageWords)
            self.plainReadings = plainReadings
            self.fingerprint = fingerprint
            self.floor = ContextSelectionConfiguration().memorySemanticFloor(forModel: model)
        }

        init(_ need: NeedSignal) {
            self.init(message: need.message, recentTurns: need.recentTurns, subjectEntities: need.extractedEntities,
                      plainReadings: [need.queryEmbedding, need.ownWordsQueryEmbeddings?.first].compactMap { $0 },
                      fingerprint: need.queryEmbeddingModelFingerprint, model: need.queryEmbeddingModelID)
        }
    }

    public static func applies(_ atom: ContextAtomDraft, in scope: TurnScope) -> Bool {
        occasion(atom, in: scope, byCloseness: true)
    }

    public static func protects(_ atom: ContextAtomDraft, in scope: TurnScope) -> Bool {
        occasion(atom, in: scope, byCloseness: false)
    }

    private static func occasion(_ atom: ContextAtomDraft, in scope: TurnScope, byCloseness: Bool) -> Bool {
        let isEngineering = atom.entities.contains { engineeringEntityKinds.contains($0.kind) }
        if isEngineering {
            let titles = atom.entities
                .filter { engineeringTitleEntityKinds.contains($0.kind) }
                .flatMap { [$0.label, $0.id] }
            return mentions(titles, haystacks: scope.haystacks)
                || mentions(titles, haystacks: [scope.subjectWords])
        }
        guard let scopingKind = scopingEntityKind(for: atom) else { return true }
        let topics = scopingTopics(atom, kind: scopingKind)
        guard !topics.isEmpty else { return true }
        if atom.kind == .memory, scopingKind == entityKind, isStandingAgreement(atom) {
            return named(topics, in: scope) || byCloseness && close(atom, in: scope)
        }
        if scopingKind == entityKind,
           scope.isPersonal,
           topics.contains(where: isPersonalTopic) {
            return true
        }
        if scopingKind == studioEntityKind, scope.isTaste { return true }
        return mentions(topics, haystacks: scope.haystacks)
            || mentions(topics, haystacks: [scope.subjectWords])
    }

    private static func named(_ topics: [String], in scope: TurnScope) -> Bool {
        let terms = Set(topics.filter { mentions([$0], haystacks: scope.haystacks + [scope.subjectWords]) }.map { words($0) })
        return terms.count > 1 || terms.contains(where: { $0.count > 1 })
    }

    private static func close(_ atom: ContextAtomDraft, in scope: TurnScope) -> Bool {
        guard let floor = scope.floor, let embedding = atom.embedding, embedding.modelFingerprint == scope.fingerprint else { return false }
        return scope.plainReadings.contains { VectorMath.cosine(embedding.values, $0) > floor }
    }

    static func scopingTopics(_ atom: ContextAtomDraft, kind: String) -> [String] {
        atom.entities
            .filter { $0.kind == kind }
            .map(\.label)
    }

    public static func hasTopics(_ atom: ContextAtomDraft) -> Bool {
        guard let kind = scopingEntityKind(for: atom) else { return false }
        return !scopingTopics(atom, kind: kind).isEmpty
    }

    private static func mentions(_ labels: [String], haystacks: [[String]]) -> Bool {
        labels.contains { label in
            let needle = words(label)
            guard !needle.isEmpty else { return false }
            return haystacks.contains { haystack in
                guard haystack.count >= needle.count else { return false }
                return (0...(haystack.count - needle.count)).contains { start in
                    haystack[start..<(start + needle.count)].elementsEqual(needle)
                }
            }
        }
    }


    static func isPersonalTopic(_ topic: String) -> Bool {
        let tokens = Set(words(topic))
        return !tokens.isDisjoint(with: [
            "personal", "personally", "feelings", "feeling", "emotional",
            "inner", "intimacy", "tenderness", "affection",
        ])
    }

    public static func isPersonalTask(_ message: String) -> Bool {
        isPersonalTask(tokens: words(message))
    }

    private static func isPersonalTask(tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return false }
        var present = Set(tokens)
        for token in tokens where token.count > 3 && token.hasSuffix("s") {
            present.insert(String(token.dropLast()))
        }
        let addressed = !present.isDisjoint(with: ["you", "your", "yours", "yourself"])
        guard addressed else { return false }
        return !present.isDisjoint(with: [
            "feeling", "feelings", "feel", "felt", "thinking", "thought",
            "thoughts", "experienced", "experience", "experiences",
            "learned", "learnt", "changed", "developed", "development",
            "taste", "tastes", "mood", "inner", "yourself", "dream", "dreams",
            "lonely", "happy", "sad", "enjoyed", "enjoying", "artistic",
        ])
    }


    public static func isTasteJudgmentTask(_ message: String) -> Bool {
        isTasteJudgmentTask(tokens: words(message))
    }

    private static func isTasteJudgmentTask(tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return false }
        let joined = " " + tokens.joined(separator: " ") + " "
        for phrase in ["design review", "art direction", "aesthetic call"]
        where joined.contains(" " + phrase + " ") {
            return true
        }
        var present = Set(tokens)
        for token in tokens where token.count > 3 && token.hasSuffix("s") {
            present.insert(String(token.dropLast()))
        }
        let asks = !present.isDisjoint(with: [
            "review", "critique", "criticism", "opinion", "verdict",
            "judge", "prefer", "better", "worse", "which",
        ]) || ["what do you think", "how does it read", "how does it look"]
            .contains { joined.contains(" " + $0 + " ") }
        guard asks else { return false }
        let aesthetic = !present.isDisjoint(with: [
            "design", "aesthetic", "aesthetics", "aesthetically", "visual",
            "visually", "typography", "typeface", "type", "palette",
            "colour", "color", "layout", "composition", "art", "artwork",
            "photograph", "photography", "film", "cinematography",
            "architecture", "beautiful", "ugly", "elegant", "style",
            "styling", "taste", "cover", "poster", "logo",
        ])
        return aesthetic
    }

    public static func isReferentialFollowup(_ message: String) -> Bool {
        isReferentialFollowup(tokens: words(message))
    }

    private static func isReferentialFollowup(tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return false }
        let short = tokens.count <= 16
        let phrases = ["do it", "fix it", "use it", "try it", "finish it", "change it", "go ahead", "keep going"]
            + (short ? ["the other"] : [])
        return [tokens.prefix(16), tokens.suffix(16)].contains { clause in
            if !Set(clause).isDisjoint(with: short ? ["that", "those", "them", "continue", "resume", "same"] : ["continue", "resume"]) { return true }
            let normalized = " " + clause.joined(separator: " ") + " "
            return phrases.contains { normalized.contains(" " + $0 + " ") }
        }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
