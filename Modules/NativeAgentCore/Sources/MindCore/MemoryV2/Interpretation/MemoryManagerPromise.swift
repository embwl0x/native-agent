import Foundation
import NativeAgentShared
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
    public let aim: DeskAim?

    package enum Binding: Codable, Sendable, Equatable {
        case new(population: String)
        case existing(id: String, updatedAt: String)
    }

    package var binding: Binding?
    package var claims: [String]?
    package var subjects: [String]?

    package var evidence: String { ([source] + (claims ?? [])).joined(separator: "\n") }

    package func independent() -> Self {
        var work = Self(words: words, when: "own_turn", source: source, prove: prove, aim: aim)
        work.claims = claims
        work.subjects = subjects
        return work
    }

    static func population(_ items: [DeskItem], including closed: [MemoryManagerSettlement]) -> String {
        var revisions = items.map { ($0.handle, $0.updatedAt) }
        for ending in closed where !items.contains(where: { $0.handle == ending.id }) {
            revisions.append((ending.id, ending.updatedAt))
        }
        return MemoryManagerLane.fingerprint(revisions.sorted { $0.0 < $1.0 }.flatMap { [$0.0, $0.1] })
    }

    package static func keptCondition(_ item: DeskItem) -> String? {
        guard let step = item.step, !step.when.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let condition = MyQueue.When(step.when, card: step.card) else { return nil }
        let words = condition.card.map { condition.stored + " " + $0 } ?? condition.stored
        return MyQueue.When(words) == condition ? words : nil
    }

    public init(words: String, when: String, source: String, prove: Bool? = nil, aim: DeskAim? = nil) {
        self.words = words; self.when = when; self.source = source
        self.prove = prove == true ? true : nil
        self.aim = aim
    }

    public static func quoted(_ source: String, in reply: String) -> Bool {
        !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && reply.contains(source)
    }

    public func validate(reply: String) throws {
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, Self.quoted(source, in: reply) else {
            throw FoundationModelsError.decodeFailed("promise requires nonempty words and exact reply source")
        }
        if let claims, aim == nil || !claims.allSatisfy({ Self.quoted($0, in: reply) }) {
            throw FoundationModelsError.decodeFailed("An ask's claims require exact reply evidence.")
        }
        if when == "keep" {
            switch binding {
            case .existing?, nil: return
            case .new?: break
            }
        }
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

    package static func parse(_ value: Any?, reply: String, incoming: String, request: MemoryManagerRequest,
                              partial: Set<String>, desk: [String: String], acts: [String: String]) throws -> (promises: [Self], manners: [String]) {
        guard let value else { return ([], []) }
        guard let rows = value as? [[String: Any]] else {
            throw FoundationModelsError.decodeFailed("promises must be an array of objects")
        }
        var promises: [Self] = []
        var manners: [String] = []
        var sources = Set<String>()
        var reports = Set<String>()
        var targets = Set<String>()
        var asks: [Int: Int] = [:]
        var links: [Int: Int] = [:]
        for (index, row) in rows.enumerated() {
            let prove = (row["prove"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil }
            guard row["prove"] == nil || prove != nil && row["basis"] as? String == "owed" else {
                throw FoundationModelsError.decodeFailed("Only owed work can name a Boolean prove.")
            }
            let subjects = prove == true ? MemoryManagerAct.changes(among: row["subjects"] as? [String] ?? [], in: request.completedActs) : []
            if prove == true, subjects.isEmpty { continue }
            guard let source = row["source"] as? String, Self.quoted(source, in: reply),
                  prove == true || sources.insert(source).inserted else {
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
                guard let key = row["act_id"] as? String, let id = acts[key], let quote = row["evidence"] as? String,
                      MemoryManagerAct.quoted(quote, by: id, in: request.completedActs, reply: reply) else {
                    throw FoundationModelsError.decodeFailed("Quote the named act's outcome exactly. Message acceptance alone does not establish delivery.")
                }
                continue
            case "owed":
                guard row["evidence"] == nil, row["act_id"] == nil else {
                    throw FoundationModelsError.decodeFailed("Classify completion evidence before naming any remaining work.")
                }
            case "unfinished":
                guard request.origin == .person, request.attribution.map({ $0.speaker == .owner }) != false,
                      !request.appAuthored, let asked = row["asked"] as? String, Self.quoted(asked, in: incoming),
                      row["evidence"] == nil, row["act_id"] == nil, row["prove"] == nil, row["when"] == nil else {
                    throw FoundationModelsError.decodeFailed("An unfinished ask quotes the user's own words of this turn exactly in asked, "
                        + "and names no time, act or proof.")
                }
            default:
                throw FoundationModelsError.decodeFailed("Name one basis per undertaking: owed, unfinished, manner, reply or act.")
            }
            guard let words = row["words"] as? String, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw FoundationModelsError.decodeFailed("promise \(promises.count) requires nonempty words")
            }
            let unfinished = row["basis"] as? String == "unfinished"
            let aim = unfinished ? DeskAim(met: row["met"] as? String, against: row["against"] as? String) : nil
            guard !unfinished || aim != nil else {
                throw FoundationModelsError.decodeFailed("An unfinished ask names what the user would call finished in met.")
            }
            let named = row["target"] as? String
            let handle = named.flatMap { desk[$0] }
            let held = handle.flatMap { id in request.openMoments.first { $0.handle == id } }
            guard let when = unfinished ? (held.flatMap(keptCondition) == nil ? "now" : "keep") : row["when"] as? String else {
                throw FoundationModelsError.decodeFailed("promise \(promises.count) requires when as a string")
            }
            guard let target = named ?? (prove == true ? "new" : nil) else {
                throw FoundationModelsError.decodeFailed("Owed work needs an exact open id, new or unresolved.")
            }
            let binding: Binding?
            if unfinished { asks[index] = promises.count }
            switch target {
            case let link where prove == true && link.hasPrefix("ask:"):
                if let ask = Int(link.dropFirst(4)) { links[promises.count] = ask }
                fallthrough
            case "new":
                binding = .new(population: request.promisePopulation)
            case "unresolved":
                binding = nil
            case _ where handle.map(partial.contains) == true || (prove == true && held == nil):
                binding = nil
            default:
                guard let item = held,
                      MyQueue.carries(item), targets.insert(item.handle).inserted else {
                    throw FoundationModelsError.decodeFailed("Use one complete open id once. Use unresolved for partial rows and keep only with can_keep.")
                }
                binding = .existing(id: item.handle, updatedAt: item.updatedAt)
            }
            guard let committed = row["committed"] as? NSNumber, CFGetTypeID(committed) == CFBooleanGetTypeID(),
                  committed.boolValue else {
                throw FoundationModelsError.decodeFailed("promise \(promises.count) requires committed=true: the reply must undertake the work, "
                    + "not offer a draft, idea, possibility or an action awaiting someone choosing it")
            }
            let moment = when == "now" ? "own_turn" : when
            let condition: String
            if prove == true, when == "keep", held.flatMap(keptCondition) == nil || handle.map(partial.contains) == true {
                condition = "own_turn"
            } else if when == "keep" {
                guard held.flatMap(keptCondition) != nil else {
                    throw FoundationModelsError.decodeFailed("Only a named existing step has a condition to keep.")
                }
                condition = "keep"
            } else {
                condition = try checkedWhen(prove == true ? "own_turn" : moment, reply: reply)
            }
            var promise = Self(words: words.trimmingCharacters(in: .whitespacesAndNewlines), when: condition, source: source, prove: prove, aim: aim)
            promise.binding = binding
            if prove == true { promise.subjects = subjects }
            promises.append(promise)
        }
        var linked = Set<Int>()
        for index in promises.indices {
            guard let row = links[index], let owner = asks[row] else { continue }
            let claim = promises[index].source
            promises[owner].claims = (promises[owner].claims ?? []) + [claim]
            linked.insert(index)
        }
        let kept = promises.indices.compactMap { index -> Self? in
            let promise = promises[index]
            if linked.contains(index) { return nil }
            if promise.prove != true && promise.aim == nil && reports.contains(promise.source) { return nil }
            return promise
        }
        return (kept, manners)
    }
}

public enum MemoryManagerPromiseCapture: Codable, Sendable {
    case ignore
    case keep(MemoryManagerPromise, target: String?, candidates: [Int])
    case settled(MemoryManagerSettlement)
    case rejected(target: String?, candidates: [Int], reason: String)
}
