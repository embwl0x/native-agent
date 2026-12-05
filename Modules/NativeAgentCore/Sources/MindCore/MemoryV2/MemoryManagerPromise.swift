import Foundation
import PersistenceCore
import SenseCore
import DeskCore
import CoreFoundation
// Blueprint: | `MemoryManagerPromise.swift` | Promise candidates, binding and capture validation |

/// What the agent said it would do later in this reply, not a request made to the agent.
public struct MemoryManagerPromise: Codable, Sendable, Equatable {
    public let words: String
    public let when: String
    public let source: String
    /// A proof owed: the reply said a thing is fixed or working with no check in the turn. It lands as the agent's own step (origin self), never one owed
    /// to the user. Absent on an ordinary promise.
    public let prove: Bool?

    public init(words: String, when: String, source: String, prove: Bool? = nil) {
        self.words = words; self.when = when; self.source = source
        self.prove = prove == true ? true : nil
    }

    public static func quoted(_ source: String, in reply: String) -> Bool {
        !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && reply.contains(source)
    }

    /// A saved meaning already holds its semantic judgment; recovery checks its evidence against the recorded reply.
    public func validate(reply: String) throws {
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, Self.quoted(source, in: reply) else {
            throw FoundationModelsError.decodeFailed("promise requires nonempty words and exact reply source")
        }
        switch when {
        case "next_turn", "own_turn", "when_user_messages": return
        default:
            if when.hasPrefix("after_card "), case .afterCard(let id)? = MyQueue.When(when),
               !id.contains(where: \.isWhitespace), reply.contains(id) { return }
            if when.hasPrefix("at "), case .at? = MyQueue.When(when) { return }
            throw FoundationModelsError.decodeFailed("promise has invalid when: \(when)")
        }
    }

    /// Absence and [] are valid. A malformed present section is never abstention.
    public static func parse(_ value: Any?, reply: String) throws -> [Self] {
        guard let value else { return [] }
        guard let rows = value as? [[String: Any]] else {
            throw FoundationModelsError.decodeFailed("promises must be an array of objects")
        }
        var promises: [Self] = []
        for row in rows {
            guard let words = row["words"] as? String, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw FoundationModelsError.decodeFailed("promise \(promises.count) requires nonempty words")
            }
            guard let when = row["when"] as? String else {
                throw FoundationModelsError.decodeFailed("promise \(promises.count) requires when as a string")
            }
            guard let source = row["source"] as? String, Self.quoted(source, in: reply) else {
                let given = (row["source"] as? String).map { "\"" + String($0.prefix(240)) + "\"" } ?? "none"
                throw FoundationModelsError.decodeFailed("promise \(promises.count) source is not word for word in the reply: \(given)")
            }
            // A JSON number is not the mark: only a real Boolean is.
            let prove = (row["prove"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil }
            guard row["prove"] == nil || prove != nil else {
                throw FoundationModelsError.decodeFailed("promise \(promises.count) requires a Boolean prove")
            }
            // The agent's own judgment that the reply did not undertake the work is an answer, not a malformed row: nothing is kept for it.
            if prove != true, let committed = row["committed"] as? NSNumber, CFGetTypeID(committed) == CFBooleanGetTypeID(),
               !committed.boolValue { continue }
            guard row["committed"] as? Bool == true || prove == true else {
                throw FoundationModelsError.decodeFailed("promise \(promises.count) requires committed=true: the reply must undertake the work, "
                    + "not offer a draft, idea, possibility or an action awaiting someone choosing it")
            }
            // A proof owed is for the agent to do on its own turn, whatever time the judgment named.
            let promise = Self(words: words.trimmingCharacters(in: .whitespacesAndNewlines), when: prove == true ? "own_turn" : when,
                               source: source, prove: prove)
            try promise.validate(reply: reply)
            promises.append(promise)
        }
        return promises
    }
}

public enum MemoryManagerPromiseCapture: Codable, Sendable {
    case ignore
    case keep(MemoryManagerPromise, target: String?, candidates: [Int])
    case settled(MemoryManagerSettlement)
}
