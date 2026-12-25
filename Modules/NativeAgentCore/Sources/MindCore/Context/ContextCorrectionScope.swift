import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `ContextCorrectionScope.swift` | `ContextCorrectionScope`: each atom's occasion worked out once, the turn's scope it is met against and the standing agreements a scope admits, never authority |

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

    struct Haystack: Sendable {
        private let words: [String]
        private let places: [String: [Int]]

        init(_ words: [String]) {
            self.words = words
            places = Dictionary(grouping: words.indices, by: { words[$0] })
        }

        func holds(_ needle: [String]) -> Bool {
            guard let first = needle.first, let starts = places[first] else { return false }
            return starts.contains { start in
                start + needle.count <= words.count && words[start..<(start + needle.count)].elementsEqual(needle)
            }
        }
    }

    struct TurnScope: Sendable {
        private let haystacks: [Haystack]
        private let plainReadings: [[Float]]
        private let fingerprint: String?
        private let floor: Double?

        init(message: String, lastExchange: some Sequence<String>, subjectEntities: Set<ContextEntity> = [],
             plainReadings: [[Float]] = [], fingerprint: String? = nil, model: String? = nil) {
            let subject = subjectEntities.flatMap { [$0.label, $0.id] }.joined(separator: "\n")
            haystacks = ([message] + lastExchange + [subject]).map { Haystack(ContextCorrectionScope.words($0)) }
            self.plainReadings = plainReadings
            self.fingerprint = fingerprint
            self.floor = ContextSelectionConfiguration().memorySemanticFloor(forModel: model)
        }

        init(_ need: NeedSignal) {
            self.init(message: need.message, lastExchange: need.lastExchange, subjectEntities: need.extractedEntities,
                      plainReadings: need.queryReadings?.plain ?? [],
                      fingerprint: need.queryEmbeddingModelFingerprint, model: need.queryEmbeddingModelID)
        }

        func mentions(_ needle: [String]) -> Bool {
            haystacks.contains { $0.holds(needle) }
        }

        func isClose(to atom: ContextAtomDraft) -> Bool {
            guard let floor, let embedding = atom.embedding, embedding.modelFingerprint == fingerprint else { return false }
            return plainReadings.contains { VectorMath.cosine(embedding.values, $0) > floor }
        }
    }

    struct Occasion: Sendable {
        private enum Bound: Sendable {
            case anywhere
            case titles
            case agreement
            case topics
        }

        let isStandingAgreement: Bool
        let hasTopics: Bool
        private let bound: Bound
        private let needles: [[String]]

        init(_ atom: ContextAtomDraft) {
            isStandingAgreement = ContextCorrectionScope.isStandingAgreement(atom)
            let kind = ContextCorrectionScope.scopingEntityKind(for: atom)
            let topics = kind.map { ContextCorrectionScope.scopingTopics(atom, kind: $0) } ?? []
            hasTopics = !topics.isEmpty
            if atom.entities.contains(where: { ContextCorrectionScope.engineeringEntityKinds.contains($0.kind) }) {
                bound = .titles
                needles = atom.entities
                    .filter { ContextCorrectionScope.engineeringTitleEntityKinds.contains($0.kind) }
                    .flatMap { [ContextCorrectionScope.words($0.label), ContextCorrectionScope.words($0.id)] }
            } else if topics.isEmpty {
                bound = .anywhere
                needles = []
            } else {
                let isTopic = kind == ContextCorrectionScope.entityKind
                bound = atom.kind == .memory && isTopic && isStandingAgreement ? .agreement : .topics
                needles = topics.map { ContextCorrectionScope.words($0) }
            }
        }

        func protects(in scope: TurnScope) -> Bool {
            switch bound {
            case .anywhere: return true
            case .titles: return needles.contains(where: scope.mentions)
            case .agreement:
                let terms = Set(needles.filter(scope.mentions))
                return terms.count > 1 || terms.contains { $0.count > 1 }
            case .topics: return needles.contains(where: scope.mentions)
            }
        }

        func applies(_ atom: ContextAtomDraft, in scope: TurnScope) -> Bool {
            if protects(in: scope) { return true }
            if case .titles = bound { return false }
            return scope.isClose(to: atom)
        }
    }

    static func scopingTopics(_ atom: ContextAtomDraft, kind: String) -> [String] {
        atom.entities
            .filter { $0.kind == kind }
            .map(\.label)
    }

    private static func words(_ text: String) -> [String] {
        RecallLexicalNormalization.words(text.lowercased())
    }
}
