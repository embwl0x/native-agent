import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SessionHistoryTail.swift` | Locate the held whole-turn boundary before projecting messages. Name the exchanges a held projection keeps in front. Compute half-budget checkpoints and final release only when the request needs a cut |

struct SessionTranscriptError: LocalizedError, Sendable {
    let errorDescription: String?
}

package struct SessionHistoryTail: Sendable {
    package struct Checkpoint: Sendable {
        package let row: Int
        package let characters: Int
        package let previousCharacters: Int
        package let threshold: Int
    }
    let laid: LaidHistory
    private let destination: String?
    private let starts: [Int]
    package var rowCount: Int { laid.rendered.count }

    init(_ laid: LaidHistory, destination: String? = nil) {
        self.destination = destination
        self.laid = laid
        starts = laid.starts.rows + (laid.rendered.isEmpty ? [] : [laid.rendered.count])
    }

    func holdsAnswer(_ identity: String, words: String) -> Bool {
        guard let row = laid.rendered.last(where: { $0.historyIdentity == identity }) else { return false }
        return row.role == "assistant" && !row.isTool && !row.isMoment && row.incompleteReplyLabel == nil
            && row.content == words && row.replayed.contains(words)
    }

    static func requireQuestion(_ id: String, in messages: [HistoryChatMessage]) throws {
        let matches = messages.filter { $0.savedMessageID == id }
        guard !id.isEmpty, matches.count == 1, matches.first?.role == "user" else {
            throw ChatOrchestrationError.underlying("The resumed turn's saved question must identify exactly one user row; repair its transcript.")
        }
    }

    package static func select(_ messages: [HistoryChatMessage], beforeQuestionID: String? = nil,
                               excludingRunID: String? = nil) -> [HistoryChatMessage] {
        let end = beforeQuestionID.flatMap { id in messages.firstIndex { $0.savedMessageID == id } } ?? messages.count
        return messages[..<end].filter {
            excludingRunID == nil || $0.savedRunID != excludingRunID
        }
    }

    package func boundary(at identity: String?) -> Int? { place(at: identity)?.boundary }

    func place(at identity: String?) -> (row: Int, boundary: Int)? {
        guard let place = identity.flatMap(HistoryPlace.init(identity:)),
              let index = laid.rendered.firstIndex(where: { $0.place.answers(place) }) else { return nil }
        return (index == 0 ? 0 : starts.first { $0 >= index }).map { (index, $0) }
    }

    private func checkpoints(halfBudgetCharacters: Int, after anchor: Int) -> [Checkpoint] {
        precondition(halfBudgetCharacters > 0)
        guard anchor < rowCount else { return [] }
        let base = laid.widths[anchor]
        var checkpoints: [Checkpoint] = []
        var crossed = 0
        var previous = base
        for start in starts where start > anchor {
            let characters = laid.widths[start]
            let multiple = (characters - base) / halfBudgetCharacters
            if multiple > crossed {
                checkpoints.append(Checkpoint(row: start, characters: characters, previousCharacters: previous,
                    threshold: base + (crossed + 1) * halfBudgetCharacters))
                crossed = multiple
            } else if start == rowCount {
                checkpoints.append(Checkpoint(row: start, characters: characters, previousCharacters: previous, threshold: characters))
            }
            previous = characters
        }
        return checkpoints
    }

    package static func halfBudgetCharacters(windowTokens: Int, outputTokens: Int, charactersPerToken: Double) throws -> Int {
        guard charactersPerToken.isFinite, charactersPerToken > 0,
              let characters = Int(exactly: (Double(ContextBudgetPolicy.inputTokens(windowTokens: windowTokens, outputTokens: outputTokens))
                * charactersPerToken / 2).rounded(.down)) else {
            throw SessionTranscriptError(errorDescription: "The measured half-budget character count is not representable.")
        }
        return max(1, characters)
    }

    package func fittingCheckpoints(halfBudgetCharacters: Int, maximumRetainedCharacters: Double,
                                   after anchor: Int = 0) -> ArraySlice<Checkpoint> {
        let candidates = checkpoints(halfBudgetCharacters: halfBudgetCharacters, after: anchor)
        guard let total = candidates.last?.characters,
              let first = candidates.firstIndex(where: { Double(total - $0.characters) <= maximumRetainedCharacters }) else {
            return candidates.suffix(1)
        }
        return candidates[first...]
    }

    func released(from anchor: Int, to row: Int) -> (exchanges: Int, characters: Int) {
        (starts.count { $0 > anchor && $0 <= row }, laid.widths[row] - laid.widths[anchor])
    }

    func exchanges(in held: SessionHistoryMessages.Result) -> Set<String> {
        guard let first = laid.rows.lastIndex(where: { $0.historyIdentity() == held.contextWindow }) else { return [] }
        return laid.rows[first...].reduce(into: []) { known, row in
            if let session = row.session, let message = row.savedMessageID { known.insert(session + "/" + message) }
            if let turn = row.facts["envelope"]?.objectValue?["answerExperienceID"]?.nonemptyString { known.insert(turn) }
        }
    }

    package func project(after checkpoint: Checkpoint) -> SessionHistoryMessages.Result {
        project(from: checkpoint.row)
    }

    package func project(from row: Int) -> SessionHistoryMessages.Result {
        SessionHistoryMessages.project(laid.rendered.dropFirst(row), destination: destination)
    }
}
