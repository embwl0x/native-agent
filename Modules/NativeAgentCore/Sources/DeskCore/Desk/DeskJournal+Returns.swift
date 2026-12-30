import Foundation
import PersistenceCore
// Blueprint: | `DeskJournal+Returns.swift` | What the journal's covered generations say in one ordered pass: the step at each older delivery, and when an item first changed from what a wait saw |

extension DeskStore {
    package func steps(at deliveries: [String: (handle: String, at: Date)]) async throws -> [String: DeskStep] {
        guard !deliveries.isEmpty else { return [:] }
        let (base, tail) = try await journal(reaching: deliveries.values.map(\.at).min() ?? .distantFuture)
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

    package func firstChange(of handle: String, from baseline: String?, since: Date) async throws -> Date? {
        let (base, tail) = try await journal(reaching: since)
        var fold = Reduction(base: base, [])
        func changed() throws -> Date? {
            guard let item = fold.item(handle), let at = DeskClock.parseISO(item.updatedAt), at > since,
                  try MyQueue.deskResult(item) != baseline else { return nil }
            return at
        }
        if let at = try changed() { return at }
        for index in tail.indices {
            fold.apply(tail[index...index])
            guard !fold.hasUnread else { throw CocoaError(.fileReadCorruptFile) }
            if tail[index].handle == handle, let at = try changed() { return at }
        }
        return nil
    }

    private func journal(reaching at: Date) async throws -> (base: DeskCompactionBase?, tail: [DeskOp]) {
        let (base, tail) = try await DurableFiles.withFileLock(opsPath) { () -> (DeskCompactionBase?, [DeskOp]) in
            let base = try readBaseUnlocked()
            let (ops, integrity) = try await readOpsUnlocked()
            guard integrity.isClean, !integrity.trailingPartialLine else { throw CocoaError(.fileReadCorruptFile) }
            let floor = base?.state.generatedTs ?? ""
            let tail = ops.filter { $0.ts > floor }
            if let base, let since = DeskClock.parseISO(base.state.generatedTs), at < since,
               let previous = try? retainedJournalUnlocked(), previous.clean, previous.compactedAt == base.compactedAt,
               previous.ops.last?.opId == base.lastCompactedOpId {
                return (previous.seed, previous.ops + tail)
            }
            return (base, tail)
        }
        guard zip(tail, tail.dropFirst()).allSatisfy({ $0.ts < $1.ts }) else { throw CocoaError(.fileReadCorruptFile) }
        return (base, tail)
    }
}
