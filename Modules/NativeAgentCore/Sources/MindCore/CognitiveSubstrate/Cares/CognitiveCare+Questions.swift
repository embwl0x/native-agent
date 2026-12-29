import Foundation
import NativeAgentShared
// Blueprint: | `CognitiveCare+Questions.swift` | `CognitiveCare.Question`: every open question under its own id, with when it was asked and last considered and the words the agent wrote for asking it outside; asking joins, only the same words are the same question |

extension CognitiveCare {
    public struct Question: Sendable, Equatable, Codable {
        public let id: UUID
        public let text: String
        public let askedAt: Date?
        public var consideredAt: Date?
        public var outside: String?

        public var told: String {
            text + (askedAt.map { " (asked \(NativeTimestampFormat.calendarDay($0)))" } ?? "")
                + (outside.map { " (outside words: \($0))" } ?? "")
        }

        func sameWords(as other: String) -> Bool {
            MemoryStorage.sameWordsKey(text) == MemoryStorage.sameWordsKey(String(other.prefix(CognitiveCare.openCharacters)))
        }
    }

    public var questionsTold: [String] { Self.told(questions, on: id, numberedBy: nil) }

    package static func told(_ open: [Question], on care: UUID, numberedBy binding: CareNumbers?) -> [String] {
        let numbers = binding?.show(care, open) ?? open.indices.map { $0 + 1 }
        if numbers == [1] { return open.map(\.told) }
        return zip(numbers, open).map { number, question in "\(number). \(question.told)" }
    }

    func openQuestion(saying words: String) -> Question? {
        if let same = questions.first(where: { $0.sameWords(as: words) }) { return same }
        let key = MemoryStorage.sameWordsKey(words)
        return zip(questions, questionsTold).first { question, told in
            [question.told, told].contains { MemoryStorage.sameWordsKey($0) == key }
        }?.0
    }

    static let letGoFelt = "let go of it"
    static let shownQuestions = 3

    public var letGo: Moment? {
        fadedAt == nil ? nil : story.last { $0.felt == Self.letGoFelt && $0.by.current == .agent && $0.at == fadedAt }
    }

    var questionsToConsider: [(number: Int, question: Question)] {
        let numbered = questions.enumerated().map { (number: $0.offset + 1, question: $0.element) }
        return Array(numbered.sorted { left, right in
            let one = left.question.consideredAt ?? .distantPast, other = right.question.consideredAt ?? .distantPast
            return one != other ? one < other : left.number < right.number
        }.prefix(Self.shownQuestions)).sorted { $0.number < $1.number }
    }

    public var isHeldAlone: Bool { with.allSatisfy { $0 == Self.ownerKey } }

    var unconsidered: Self {
        var care = self
        care.lastLook = nil
        care.questions = questions.map { var question = $0; question.consideredAt = nil; return question }
        return care
    }

    func question(_ words: String, askedAt: Date?) -> Question {
        let text = String(words.prefix(Self.openCharacters))
        let asked = askedAt.map { String($0.timeIntervalSince1970) } ?? ""
        return Question(id: StableHash.sha256UUID(utf8: ["care.question", id.uuidString, asked, text].joined(separator: "|")), text: text, askedAt: askedAt)
    }

    mutating func ask(_ words: String, outside: String? = nil, at now: Date) {
        guard !words.isEmpty else { return }
        var held = questions.first { $0.sameWords(as: words) } ?? question(words, askedAt: now)
        if let outside { held.outside = String(outside.prefix(Self.openCharacters)) }
        questions = [held] + questions.filter { $0.id != held.id }
    }

    static func joined(_ held: [Question], _ incoming: [Question]) -> [Question] {
        incoming.reduce(into: held) { kept, question in
            if !kept.contains(where: { $0.sameWords(as: question.text) }) { kept.append(question) }
        }
    }
}
