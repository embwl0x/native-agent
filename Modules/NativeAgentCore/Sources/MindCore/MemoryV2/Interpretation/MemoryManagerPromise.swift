import Foundation
import PersistenceCore
import SenseCore
import DeskCore
import CoreFoundation
// Blueprint: | `MemoryManagerPromise.swift` | Promise candidates and the standing conduct handed on beside them, binding and capture validation |

public struct MemoryManagerPromise: Codable, Sendable, Equatable {
    public let words: String
    public let when: String
    public let source: String
    public let prove: Bool?

    package enum Binding: Codable, Sendable, Equatable {
        case new(population: String)
        case existing(id: String, updatedAt: String)
    }

    package var binding: Binding?

    package static func population(_ items: [DeskItem]) -> String {
        MemoryManagerLane.fingerprint(items.sorted { $0.handle < $1.handle }.flatMap { [$0.handle, $0.updatedAt] })
    }

    package static func keptCondition(_ item: DeskItem) -> String? {
        guard let step = item.step, !step.when.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let condition = MyQueue.When(step.when, card: step.card) else { return nil }
        let words = condition.card.map { condition.stored + " " + $0 } ?? condition.stored
        return MyQueue.When(words) == condition ? words : nil
    }

    public init(words: String, when: String, source: String, prove: Bool? = nil) {
        self.words = words; self.when = when; self.source = source
        self.prove = prove == true ? true : nil
    }

    public static func quoted(_ source: String, in reply: String) -> Bool {
        !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && reply.contains(source)
    }

    public func validate(reply: String) throws {
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, Self.quoted(source, in: reply) else {
            throw FoundationModelsError.decodeFailed("promise requires nonempty words and exact reply source")
        }
        if when == "keep", case .existing? = binding { return }
        _ = try Self.checkedWhen(when, reply: reply)
    }

    private static func checkedWhen(_ when: String, reply: String) throws -> String {
        switch when {
        case "next_turn", "own_turn", "when_user_messages": return when
        default:
            if when.hasPrefix("after_card "), case .afterCard(let id)? = MyQueue.When(when),
               !id.contains(where: \.isWhitespace), reply.contains(id) { return when }
            if when.hasPrefix("at "), let condition = MyQueue.When(when), case .at = condition { return condition.stored }
            throw FoundationModelsError.decodeFailed("promise has invalid when: \(when)")
        }
    }

    package static func parse(_ value: Any?, reply: String, request: MemoryManagerRequest,
                              partial: Set<String>) throws -> (promises: [Self], manners: [String]) {
        guard let value else { return ([], []) }
        guard let rows = value as? [[String: Any]] else {
            throw FoundationModelsError.decodeFailed("promises must be an array of objects")
        }
        var promises: [Self] = []
        var manners: [String] = []
        var sources = Set<String>()
        var reports = Set<String>()
        var targets = Set<String>()
        for row in rows {
            guard let source = row["source"] as? String, Self.quoted(source, in: reply), sources.insert(source).inserted else {
                throw FoundationModelsError.decodeFailed("Give each undertaking one distinct exact clause from the reply.")
            }
            switch row["basis"] as? String {
            case "manner":
                guard row["target"] == nil, row["prove"] == nil, row["act_id"] == nil, row["evidence"] == nil else {
                    throw FoundationModelsError.decodeFailed("Standing conduct cannot also name work.")
                }
                manners.append(source)
                continue
            case "reply":
                guard let quote = row["evidence"] as? String, Self.quoted(quote, in: reply), !source.contains(quote),
                      request.replyDelivered || Self.quoted(quote, in: request.callerReply ?? ""),
                      row["act_id"] == nil, row["prove"] == nil else {
                    throw FoundationModelsError.decodeFailed("Quote the actual report in a delivered answer, apart from the undertaking.")
                }
                reports.insert(quote)
                continue
            case "act":
                guard let id = row["act_id"] as? String, let quote = row["evidence"] as? String,
                      MemoryManagerAct.quoted(quote, by: id, in: request.completedActs, reply: reply) else {
                    throw FoundationModelsError.decodeFailed("Quote the named act's outcome exactly. Message acceptance alone does not establish delivery.")
                }
                continue
            case "owed":
                guard row["evidence"] == nil, row["act_id"] == nil else {
                    throw FoundationModelsError.decodeFailed("Classify completion evidence before naming any remaining work.")
                }
            default:
                throw FoundationModelsError.decodeFailed("Name one basis per undertaking: owed, manner, reply or act.")
            }
            guard let words = row["words"] as? String, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw FoundationModelsError.decodeFailed("promise \(promises.count) requires nonempty words")
            }
            guard let when = row["when"] as? String else {
                throw FoundationModelsError.decodeFailed("promise \(promises.count) requires when as a string")
            }
            guard let target = row["target"] as? String else {
                throw FoundationModelsError.decodeFailed("Owed work needs an exact open id, new or unresolved.")
            }
            let binding: Binding?
            switch target {
            case "new":
                binding = partial.isEmpty ? .new(population: population(request.openMoments)) : nil
            case "unresolved":
                binding = nil
            default:
                guard let item = request.openMoments.first(where: { $0.handle == target }),
                      MyQueue.entry(item) != nil, !partial.contains(target), targets.insert(target).inserted,
                      when != "keep" || keptCondition(item) != nil else {
                    throw FoundationModelsError.decodeFailed("Use one complete open id once. Use unresolved for partial rows and keep only with can_keep.")
                }
                binding = .existing(id: target, updatedAt: item.updatedAt)
            }
            let prove = (row["prove"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil }
            guard row["prove"] == nil || prove != nil else {
                throw FoundationModelsError.decodeFailed("promise \(promises.count) requires a Boolean prove")
            }
            guard let committed = row["committed"] as? NSNumber, CFGetTypeID(committed) == CFBooleanGetTypeID(),
                  committed.boolValue else {
                throw FoundationModelsError.decodeFailed("promise \(promises.count) requires committed=true: the reply must undertake the work, "
                    + "not offer a draft, idea, possibility or an action awaiting someone choosing it")
            }
            let moment = when == "now" ? "at " + ISO8601DateFormatter().string(from: Date()) : when
            let condition: String
            if when == "keep" {
                guard case .existing? = binding else {
                    throw FoundationModelsError.decodeFailed("Only a named existing step has a condition to keep.")
                }
                condition = "keep"
            } else {
                condition = try checkedWhen(prove == true ? "own_turn" : moment, reply: reply)
            }
            var promise = Self(words: words.trimmingCharacters(in: .whitespacesAndNewlines), when: condition, source: source, prove: prove)
            promise.binding = binding
            promises.append(promise)
        }
        return (promises.filter { $0.prove == true || !reports.contains($0.source) }, manners)
    }
}

public enum MemoryManagerPromiseCapture: Codable, Sendable {
    case ignore
    case keep(MemoryManagerPromise, target: String?, candidates: [Int])
    case settled(MemoryManagerSettlement)
    case rejected(target: String?, candidates: [Int], reason: String)
}
