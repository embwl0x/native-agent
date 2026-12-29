import Foundation
import PersistenceCore
// Blueprint: | `CognitiveSubstrate+CareNightAnswers.swift` | `CareNightAnswer`: how a night's care lines name the open questions it was shown and what its answers do to them |

struct CareNightAnswer: Sendable, Equatable {
    enum Act: Sendable, Equatable {
        case settled(String)
        case letGo
        case folded(String)
    }

    var key: String
    var act: Act
    var care: String { String(key.prefix { $0 != "." }) }

    init?(_ line: String) {
        func clean(_ text: Substring) -> String {
            text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "[]")))
        }
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower.hasPrefix("let go:") {
            key = clean(text.dropFirst(7)).lowercased()
            act = .letGo
        } else {
            let folds = lower.hasPrefix("fold:")
            guard folds || lower.hasPrefix("settled:") else { return nil }
            let parts = text.dropFirst(folds ? 5 : 8).split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let words = clean(parts[1])
            guard !words.isEmpty else { return nil }
            key = clean(parts[0]).lowercased()
            act = folds ? .folded(words) : .settled(words)
        }
    }

    func questions(of shown: CognitiveCare, in night: CognitiveCareNight) -> [CognitiveCare.Question] {
        let named = night.shownQuestions[key] ?? []
        if case .folded = act { guard key == care else { return [] } } else { guard named.count == 1 else { return [] } }
        return shown.questions.filter { named.contains($0.id) }
    }

    var felt: String {
        switch act {
        case .settled: "settled"
        case .letGo: "let it go"
        case .folded: "folded together"
        }
    }

    func note(about questions: [CognitiveCare.Question]) -> String {
        switch act {
        case .settled(let how): how
        case .letGo: "let go: " + questions.map(\.text).joined(separator: " | ")
        case .folded(let words): words
        }
    }
}

extension CognitiveSubstrate {
    static func careNightQuestions(_ care: CognitiveCare, key: String) -> String {
        let open = care.questions
        guard open.count > 1 else { return open.first?.told ?? "" }
        let shown = care.questionsToConsider
        return shown.map { "[\(key).\($0.number)] \($0.question.told)" }.joined(separator: " | ")
            + (open.count > shown.count ? " | and \(open.count - shown.count) more open" : "")
    }

    static func careOwesNight(_ care: CognitiveCare, at now: Date) -> Bool {
        guard let horizon = careFadeHorizon(care.depth) else { return false }
        return now.timeIntervalSince(careLastMoved(care)) > horizon && care.questions.contains { $0.consideredAt == nil }
    }

    static func careNightStillOpen(_ live: [CognitiveCare], besides moved: Set<UUID>, at now: Date) -> [CognitiveCare] {
        live.compactMap { care -> (care: CognitiveCare, owed: Bool, considered: Date, lastMoved: Date)? in
            guard care.open != nil, !moved.contains(care.id) else { return nil }
            let owed = careOwesNight(care, at: now), lastMoved = careLastMoved(care)
            guard owed || (care.depth != .now && now.timeIntervalSince(lastMoved) >= careStuckAfter) else { return nil }
            return (care, owed, care.questions.map { $0.consideredAt ?? .distantPast }.min() ?? .distantPast, lastMoved)
        }
        .sorted { one, other in
            if one.owed != other.owed { return one.owed }
            return one.considered != other.considered ? one.considered < other.considered : one.lastMoved < other.lastMoved
        }
        .prefix(dreamOpenCares)
        .map(\.care)
    }

    static func applyCareAnswers(_ night: CognitiveCareNight, original: [UUID: CognitiveCare], at now: Date,
                                 cares: inout [UUID: CognitiveCare], changed: inout [UUID], settled: inout Int, letGo: inout Int) -> [JSONValue] {
        var outcomes: [JSONValue] = []
        for line in night.answers {
            func outcome(_ result: String, care: UUID? = nil) {
                var fields: [String: JSONValue] = ["answer": .string(line), "outcome": .string(result)]
                if let care { fields["care"] = .string(care.uuidString) }
                outcomes.append(.object(fields))
            }
            guard let answer = CareNightAnswer(line), let shown = night.keys[answer.care] else {
                outcome("skipped: not a settled, let go or fold line for a shown key"); continue
            }
            let meant = answer.questions(of: shown, in: night)
            guard !meant.isEmpty else { outcome("skipped: names no one question this night showed", care: shown.id); continue }
            guard var care = cares[shown.id], care.fadedAt == nil else {
                outcome("skipped: missing or faded care", care: shown.id); continue
            }
            let closing = care.questions.filter { question in meant.contains { $0.id == question.id } }
            guard original[care.id]?.unconsidered == shown.unconsidered else {
                care.record(.init(at: now, moved: 0, by: .agent, felt: "dreamed",
                    note: "dream about \(meant.map(\.text).joined(separator: " | ")): \(answer.note(about: meant))", source: night.source))
                cares[care.id] = care
                changed.append(care.id)
                outcome("dreamed: care changed; question stays open", care: care.id)
                continue
            }
            guard !closing.isEmpty else { outcome("skipped: already answered tonight", care: care.id); continue }
            var folded: String?
            if case .folded(let words) = answer.act { folded = words }
            var moment = CognitiveCare.Moment(at: now, moved: 0, by: .agent, felt: answer.felt, note: answer.note(about: closing),
                source: night.source, closedGap: folded == nil ? true : nil, answered: folded == nil ? true : nil)
            moment.closed = closing
            care.record(moment) { care in
                care.questions.removeAll { question in closing.contains(question) && folded.map { !question.sameWords(as: $0) } ?? true }
                if let folded { care.ask(folded, at: now) }
            }
            cares[care.id] = care
            changed.append(care.id)
            switch answer.act {
            case .settled: settled += 1
            case .letGo: letGo += 1
            case .folded: break
            }
            outcome(answer.felt, care: care.id)
        }
        return outcomes
    }

    static func considerCareQuestions(_ night: CognitiveCareNight, at now: Date, cares: inout [UUID: CognitiveCare], changed: inout [UUID]) {
        let shown = Set(night.shownQuestions.values.joined())
        for var care in Array(cares.values) where care.questions.contains(where: { shown.contains($0.id) }) {
            care.questions = care.questions.map { question in
                var question = question
                if shown.contains(question.id) { question.consideredAt = now }
                return question
            }
            cares[care.id] = care
            changed.append(care.id)
        }
    }
}
