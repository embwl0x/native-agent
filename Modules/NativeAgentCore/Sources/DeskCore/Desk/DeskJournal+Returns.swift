import Foundation
import PersistenceCore
// Blueprint: | `DeskJournal+Returns.swift` | Read the step at each older delivery in one ordered pass over the covered journal generations |

extension DeskStore {
    package func steps(at deliveries: [String: (handle: String, at: Date)]) async throws -> [String: DeskStep] {
        guard !deliveries.isEmpty else { return [:] }
        let (base, tail) = try await DurableFiles.withFileLock(opsPath) { () -> (DeskCompactionBase?, [DeskOp]) in
            let base = try readBaseUnlocked()
            let (ops, integrity) = try await readOpsUnlocked()
            guard integrity.isClean, !integrity.trailingPartialLine else { throw CocoaError(.fileReadCorruptFile) }
            let floor = base?.state.generatedTs ?? ""
            let tail = ops.filter { $0.ts > floor }
            if let base, let since = DeskClock.parseISO(base.state.generatedTs), deliveries.values.contains(where: { $0.at < since }),
               let previous = try? retainedJournalUnlocked(), previous.clean, previous.compactedAt == base.compactedAt,
               previous.ops.last?.opId == base.lastCompactedOpId {
                return (previous.seed, previous.ops + tail)
            }
            return (base, tail)
        }
        guard zip(tail, tail.dropFirst()).allSatisfy({ $0.ts < $1.ts }) else { throw CocoaError(.fileReadCorruptFile) }
        var fold = Reduction(base: base, [])
        var results: [String: DeskStep] = [:]
        var remaining = tail[...]
        let start = base.flatMap { DeskClock.parseISO($0.state.generatedTs) } ?? .distantPast
        for (id, delivery) in deliveries.sorted(by: { $0.value.at < $1.value.at }) where delivery.at >= start {
            let boundary = DeskClock.nowISO(delivery.at)
            let next = remaining.prefix { $0.ts <= boundary }
            fold.apply(next)
            remaining = remaining.dropFirst(next.count)
            guard !fold.hasUnread else { break }
            results[id] = fold.item(delivery.handle)?.step
        }
        return results
    }
}
