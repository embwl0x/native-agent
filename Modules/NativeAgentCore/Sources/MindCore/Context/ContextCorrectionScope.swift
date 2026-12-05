import Foundation
import PersistenceCore

// Blueprint: | `ContextCorrectionScope.swift` | `ContextCorrectionScope`: canonical scope gates, never authority |

/// Applicability grants no authority: only canonical topics scope corrections; attention cannot widen them. Graph relations require endpoint matches
/// (`outsideContextScope` otherwise); unscoped atoms stay global.
public enum ContextCorrectionScope {
    public static let entityKind = "context_topic"
    public static let relationshipEntityKind = "kg_entity"
    /// STUDIO pointers are scoped by work title, creator and medium, never judgment text.
    public static let studioEntityKind = "studio_work"

    static func scopingEntityKind(for kind: ContextAtomKind) -> String? {
        switch kind {
        case .correction: entityKind
        case .relationship: relationshipEntityKind
        default: nil
        }
    }

    /// Scope comes from the atom's own metadata, never ambient attention.
    static func scopingEntityKind(for atom: ContextAtomDraft) -> String? {
        if let byKind = scopingEntityKind(for: atom.kind) { return byKind }
        if atom.entities.contains(where: { $0.kind == entityKind }) { return entityKind }
        return atom.entities.contains { $0.kind == studioEntityKind } ? studioEntityKind : nil
    }

    public static let engineeringEntityKinds: Set<String> = [
        "desk_handle", "project",
    ]

    /// Only an item's title names specific work; the shared project label would admit the entire backlog whenever the product is mentioned.
    public static let engineeringTitleEntityKinds: Set<String> = [
        "desk_handle",
    ]

    public struct TurnScope: Sendable {
        let haystacks: [[String]]
        let subjectWords: [String]
        let isPersonal: Bool
        let isTaste: Bool

        public init(message: String, recentTurns: [String], subjectEntities: Set<ContextEntity> = []) {
            let messageWords = ContextCorrectionScope.words(message)
            var haystacks = [messageWords]
            // Carry scope through a short referential follow-up, not through a greeting or an unrelated topic simply because it follows work.
            if ContextCorrectionScope.isReferentialFollowup(tokens: messageWords) {
                for turn in recentTurns.suffix(2) {
                    haystacks.append(ContextCorrectionScope.words(turn))
                }
            }
            self.haystacks = haystacks
            // Extracted turn subjects work across languages; ambient attention grants no scope.
            let subjectText = subjectEntities.flatMap { [$0.label, $0.id] }.joined(separator: "\n")
            self.subjectWords = ContextCorrectionScope.words(subjectText)
            self.isPersonal = ContextCorrectionScope.isPersonalTask(tokens: messageWords)
            self.isTaste = ContextCorrectionScope.isTasteJudgmentTask(tokens: messageWords)
        }
    }

    public static func applies(
        _ atom: ContextAtomDraft, message: String, recentTurns: [String],
        subjectEntities: Set<ContextEntity> = []
    ) -> Bool {
        applies(atom, in: TurnScope(message: message, recentTurns: recentTurns, subjectEntities: subjectEntities))
    }

    public static func applies(_ atom: ContextAtomDraft, in scope: TurnScope) -> Bool {
        // Backlog always needs current-turn evidence; ambient attention and a shared project name do not identify a work item.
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
        // Inner-life questions admit personal corrections without a literal topic match.
        if scopingKind == entityKind,
           scope.isPersonal,
           topics.contains(where: isPersonalTopic) {
            return true
        }
        // A taste judgment can admit a studio pointer without naming the work; message length grants no admission.
        if scopingKind == studioEntityKind, scope.isTaste { return true }
        return mentions(topics, haystacks: scope.haystacks)
            || mentions(topics, haystacks: [scope.subjectWords])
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


    // English-only intent shortcuts supplement cross-script literal topics and structured subjects.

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
        // Bare "think" and "like" also occur in operational questions and cannot establish personal intent.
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
        // Bare singulars admit plural objects; fixed-set membership keeps a mistaken singular from inventing a match.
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

    /// Incidental pronouns in greetings or weather questions must not carry work forward.
    public static func isReferentialFollowup(_ message: String) -> Bool {
        isReferentialFollowup(tokens: words(message))
    }

    private static func isReferentialFollowup(tokens: [String]) -> Bool {
        guard !tokens.isEmpty, tokens.count <= 16 else { return false }
        if !Set(tokens).isDisjoint(with: ["that", "those", "them", "continue", "resume", "same"]) { return true }
        let normalized = " " + tokens.joined(separator: " ") + " "
        return ["do it", "fix it", "use it", "try it", "finish it", "change it", "go ahead", "keep going"]
            .contains { normalized.contains(" " + $0 + " ") }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
