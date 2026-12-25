import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `KnowHow.swift` | What the agent learned about doing something belongs to the act it names, in its words or else in the evidence it came from; the night is shown the lessons it may read on the acts that surprised it, those about a failure met again first, each with how it has done since and the hand that carries it, then the hands that stand before those acts with how they do, and each lesson it was shown whole under a key of that night bound to that text |

enum KnowHow {
    private static let nightCharacters = 6_000

    static func acts(in record: MindCore.MemoryRecord) -> Set<String> {
        guard (record.memoryKind ?? MemoryRecallScoring.kind(of: record.extras)) == "skill"
                || record.extras?.objectValue?["lesson_kind"] != nil else { return [] }
        let said = named(in: record.text)
        return said.isEmpty ? named(in: record.evidence?.objectValue?["words"]?.stringValue ?? "") : said
    }

    static func named(in text: String) -> Set<String> {
        Set(text.matches(of: /[a-z][a-zA-Z0-9_]*(?:\.[a-z][a-zA-Z0-9_]*)+/).compactMap { match in
            let name = String(match.output)
            return AppActionBinding.declaredBinding(name) == nil ? nil : ToolNameAliases.actionKey(name)
        })
    }

    struct Shown: Sendable {
        let key: String
        let id: String
        let hash: String
        let acts: Set<String>
        let failure: Failure?
        let line: String
    }

    static func dreamt(on night: String, through: Date, dataRoot: URL) async throws -> [Shown] {
        let acts = named(in: night), failures = Set(DreamSurprises.entries(in: night).compactMap { failure(in: $0) })
        guard !acts.isEmpty else { return [] }
        let hands = try await Self.hands(dataRoot: dataRoot, through: through).filter { acts.contains($0.hand.verb) }
        let lessons = try await MemoryStore.resolvedOwner(dataRoot: dataRoot).listMemory(kind: nil)
            .filter { $0.extras?.objectValue?["lesson_kind"] != nil }
        let proofs = lessons.isEmpty ? [:] : try await Self.proofs(dataRoot: dataRoot, through: through)
        let read = DreamMemoryReading.eligible(lessons, dataRoot: dataRoot).map { record -> (record: MindCore.MemoryRecord, failure: Failure?, acts: Set<String>, again: Bool, at: String) in
            let from = record.evidence?.objectValue?["words"]?.stringValue.flatMap { failure(in: $0) }
            return (record: record, failure: from, acts: Self.acts(in: record).union(from.map { [$0.act] } ?? []),
                    again: from.map(failures.contains) ?? false, at: record.updatedAt ?? "")
        }.filter { !$0.acts.isDisjoint(with: acts) }.sorted {
            $0.again == $1.again ? ($0.at, $0.record.id) > ($1.at, $1.record.id) : $0.again
        }
        var left = nightCharacters, shown: [Shown] = []
        for lesson in read {
            let text = DreamPart.redact(lesson.record.text), key = text == lesson.record.text ? "k\(shown.count + 1)" : ""
            let proof = proofs[MemoryStorage.contextRecordID(lesson.record.id)].map { " (" + $0.words + ")" } ?? ""
            let hand = hands.first { $0.hand.lessons.contains(MemoryStorage.contextRecordID(lesson.record.id)) }
                .map { " (carried by my hand \($0.hand.name): \($0.proof.words))" } ?? ""
            let line = (key.isEmpty ? "" : "[\(key)] ") + lesson.acts.intersection(acts).sorted().joined(separator: ", ") + ": " + text + proof + hand
            guard line.count <= left else { continue }
            left -= line.count
            shown.append(Shown(key: key, id: lesson.record.id, hash: SHA256Hex.of(utf8: lesson.record.text), acts: lesson.acts,
                               failure: lesson.failure, line: line))
        }
        for (hand, proof) in hands {
            let line = DreamPart.redact("\(hand.verb): my hand \(hand.name) stands before it and does this: \(hand.does) (\(proof.words))")
            guard line.count <= left else { continue }
            left -= line.count
            shown.append(Shown(key: "", id: hand.id, hash: hand.version, acts: [hand.verb], failure: nil, line: line))
        }
        return shown
    }

    static func savedAlike(dataRoot: URL, since: Date, through: Date) async throws -> [(act: String, ids: [String])] {
        let own = DreamMemoryReading.eligible(try await MemoryStore.resolvedOwner(dataRoot: dataRoot).listMemory(kind: nil)
            .filter { $0.extras?.objectValue?["lesson_kind"] == nil }, dataRoot: dataRoot)
        func at(_ record: MindCore.MemoryRecord) -> Date {
            NativeTimestampFormat.parseOptionalISO8601FractionalFirst(record.createdAt) ?? .distantPast
        }
        let pairs = own.flatMap { record in acts(in: record).map { (act: $0, record: record) } }
        var offered: Set<[String]> = []
        return Dictionary(grouping: pairs, by: \.act).sorted { $0.key < $1.key }.compactMap { act, said in
            let records = said.map(\.record).sorted { (at($0), $0.id) > (at($1), $1.id) }, ids = records.map(\.id)
            guard records.count > 1, at(records[0]) > since, at(records[0]) <= through, offered.insert(ids).inserted else { return nil }
            return (act, ids)
        }
    }
}
