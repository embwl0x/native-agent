import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MyQueueCarried.swift` | MY QUEUE's per-moment run reservations and owed Desk settlements. |

package enum MyQueueCarried {
    package struct Watch: Codable, Sendable, Equatable {
        package let stamp: String
        package let fields: JSONValue
        package let coverage: String
        package let missed: Bool?
        package let pages: Set<String>?
        package let reads: [String: JSONValue]?
        package let scope: String?

        package init(stamp: String, fields: JSONValue, coverage: String, pages: Set<String>? = nil, missed: Bool? = nil,
                     reads: [String: JSONValue]? = nil, scope: String? = nil) {
            self.stamp = stamp
            self.fields = fields
            self.coverage = coverage
            self.missed = missed
            self.pages = pages
            self.reads = reads
            self.scope = scope
        }

        package static func missing(_ last: Watch?, stamp: String) -> Watch {
            Watch(stamp: stamp, fields: last?.fields ?? .null, coverage: last?.coverage ?? "none", pages: last?.pages, missed: true)
        }
    }

    package struct Run: Codable, Sendable, Equatable {
        package var key: String?
        package var once: String?
        package var lifeID: String?
        package var habitReceipt: JSONValue?
        package var watch: Watch?
        package var done: Bool?
    }

    package struct Settlement: Codable, Sendable, Equatable {
        package let id: String
        package let lifeID: String
        package let item: JSONValue
        package let fingerprint: String
        package let notes: [String]
        package let reason: String
        let awaitsSpeech: Bool?
        package var finished: Bool? = nil

        func savedEntry() throws -> MyQueue.Entry {
            guard let item = DeskItem.fromJSON(self.item), let entry = MyQueue.entry(item) else {
                throw PersistenceCoreError.ioFailure("The intention's settlement snapshot is unreadable.")
            }
            return entry
        }

        func ending(for saved: MyQueue.Entry, current: MyQueue.Entry?) -> String? {
            guard awaitsSpeech != true, reason != "said", case .once = MyQueue.until(saved), saved.step.aim == nil,
                  current?.step.sameFiling(as: saved.step) == true else { return nil }
            return reason
        }
    }

    struct Ledger: Codable, Sendable, Equatable {
        var carriedRuns: [Run]?
        var carriedSettlements: [Settlement]?
    }

    package static func url(_ root: URL) -> URL { root.appendingPathComponent("desk/my-queue-carried.json") }

    package static func occurrenceDate(_ once: String) -> Date? {
        let parts = once.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[0] == "queue", !parts[1].isEmpty,
              let epoch = TimeInterval(parts[2]), epoch.isFinite else { return nil }
        return Date(timeIntervalSince1970: epoch)
    }

    private static func openHandles(_ store: DeskStore) async throws -> Set<String> {
        Set(MyQueue.entries(try await store.liveState()).map { $0.item.handle })
    }

    private static func kept(_ runs: [Run], open: Set<String>) -> [Run] {
        runs.filter { run in
            guard let key = run.key, key.hasPrefix("carry.") else { return true }
            return open.contains(String(key.dropFirst("carry.".count)))
        }
    }

    package static func run(once: String, dataRoot: URL, includingPreviousFor handle: String? = nil) async throws -> Run? {
        let life = try DataRootLife.current(in: dataRoot)
        let runs = try ledger(dataRoot).read().carriedRuns
        if let exact = runs?.last(where: { $0.once == once && DataRootLife.life(of: $0.lifeID) == life }) { return exact }
        guard let handle else { return nil }
        return runs?.last { $0.key == "carry." + handle && DataRootLife.life(of: $0.lifeID) == life }
    }

    @discardableResult
    package static func keep(_ item: DeskItem, once: String, receipt: JSONValue, noteAwaitingSpeech: String? = nil,
                             watch: Watch? = nil, quiet: Bool = false, store: DeskStore) async throws -> Settlement? {
        let dataRoot = store.dataRoot
        let life = try DataRootLife.current(in: dataRoot)
        return try await DurableFiles.withFileLock(store.opsPath) {
            let open = try await openHandles(store)
            return try ledger(dataRoot).edit { ledger in
                var runs = ledger.carriedRuns ?? []
                runs.removeAll { $0.key == "carry." + item.handle }
                runs.append(Run(key: "carry." + item.handle, once: once, lifeID: life, habitReceipt: receipt, watch: watch, done: quiet ? true : nil))
                ledger.carriedRuns = kept(runs, open: open)
                guard let noteAwaitingSpeech else { return nil }
                if let owed = ledger.carriedSettlements?.first(where: {
                    $0.finished != true && $0.lifeID == life && $0.item.objectValue?["handle"] == .string(item.handle) && $0.fingerprint == once
                }) {
                    return owed
                }
                let debt = Settlement(id: UUID().uuidString, lifeID: life, item: item.toJSON(), fingerprint: once,
                    notes: [noteAwaitingSpeech], reason: "habit finished", awaitsSpeech: true)
                ledger.carriedSettlements = (ledger.carriedSettlements ?? []) + [debt]
                return debt
            }
        }
    }

    package static func withdrawUnstarted(once: String, receipt: JSONValue, previous: Run?, dataRoot: URL) async throws {
        let life = try DataRootLife.current(in: dataRoot)
        try ledger(dataRoot).edit { ledger in
            guard let index = ledger.carriedRuns?.firstIndex(where: {
                $0.once == once && DataRootLife.life(of: $0.lifeID) == life && $0.done != true && $0.habitReceipt == receipt
            }) else { return }
            if let previous, previous.watch != nil { ledger.carriedRuns?[index] = previous }
            else { ledger.carriedRuns?.remove(at: index) }
        }
    }

    package static func delivered(_ item: DeskItem, once: String, notes: [String], reason: String,
                                  store: DeskStore) async throws -> Settlement {
        let life = try DataRootLife.current(in: store.dataRoot)
        let debt = Settlement(id: UUID().uuidString, lifeID: life, item: item.toJSON(), fingerprint: once,
                              notes: notes, reason: reason, awaitsSpeech: nil)
        return try await DurableFiles.withFileLock(store.opsPath) {
            let open = try await openHandles(store)
            return try ledger(store.dataRoot).edit { ledger in
                var runs = ledger.carriedRuns ?? []
                let earlier = runs.last { $0.once == once && DataRootLife.life(of: $0.lifeID) == life }
                runs.removeAll { $0.key == "carry." + item.handle }
                runs.append(Run(key: "carry." + item.handle, once: once, lifeID: life, habitReceipt: earlier?.habitReceipt, watch: earlier?.watch, done: true))
                ledger.carriedRuns = kept(runs, open: open)
                if let owed = ledger.carriedSettlements?.first(where: {
                    $0.finished != true && $0.lifeID == life && $0.item.objectValue?["handle"] == .string(item.handle) && $0.fingerprint == once
                }) {
                    if owed.awaitsSpeech != true { return owed }
                    ledger.carriedSettlements?.removeAll { $0.id == owed.id }
                }
                ledger.carriedSettlements = (ledger.carriedSettlements ?? []) + [debt]
                return debt
            }
        }
    }

    package static func owedSettlements(dataRoot: URL) async throws -> [Settlement] {
        let life = try DataRootLife.current(in: dataRoot)
        return try ledger(dataRoot).read().carriedSettlements?.filter { $0.lifeID == life && $0.finished != true } ?? []
    }

    @discardableResult
    package static func finish(
        _ debt: Settlement, store: DeskStore, keepProof: Bool = false
    ) async throws -> Bool {
        try await DurableFiles.withFileLock(store.opsPath) {
            guard try await owedSettlements(dataRoot: store.dataRoot).contains(debt) else { return false }
            let saved = try debt.savedEntry()
            if debt.awaitsSpeech == true,
               let current = try await MyQueue.entry(saved.item.handle, store: store), current.step.sameFiling(as: saved.step),
               try await run(once: debt.fingerprint, dataRoot: store.dataRoot) != nil { return false }
            if let current = try await MyQueue.entry(saved.item.handle, store: store), let reason = debt.ending(for: saved, current: current) {
                try await MyQueue.settleDelivered(current, why: reason, store: store)
                return true
            }
            try await store.recordCarriedNotes(debt.notes, for: saved.item, once: debt.fingerprint)
            try await markFinished([debt], keepProof: keepProof, dataRoot: store.dataRoot)
            return true
        }
    }

    static func markFinished(_ debts: [Settlement], keepProof: Bool, dataRoot: URL) async throws {
        guard !debts.isEmpty else { return }
        try ledger(dataRoot).edit { ledger in
            for debt in debts {
                if keepProof, debt.awaitsSpeech != true {
                    if let index = ledger.carriedSettlements?.firstIndex(where: { $0.id == debt.id }) {
                        ledger.carriedSettlements?[index].finished = true
                    }
                } else {
                    ledger.carriedSettlements?.removeAll { $0.id == debt.id }
                }
            }
        }
    }

    package static func finishedSettlements(dataRoot: URL) async throws -> [Settlement] {
        let life = try DataRootLife.current(in: dataRoot)
        return try ledger(dataRoot).read().carriedSettlements?.filter { $0.lifeID == life && $0.finished == true } ?? []
    }

    package static func isFinished(_ id: String, dataRoot: URL) async throws -> Bool {
        let life = try DataRootLife.current(in: dataRoot)
        return try ledger(dataRoot).read().carriedSettlements?.contains { $0.id == id && $0.lifeID == life && $0.finished == true } ?? false
    }

    package static func clearFinished(_ id: String, dataRoot: URL) async throws {
        try ledger(dataRoot).edit { ledger in
            ledger.carriedSettlements?.removeAll { $0.id == id && $0.finished == true }
        }
    }

    private static func ledger(_ root: URL) -> Kept<Ledger> { .at(url(root), empty: Ledger(), form: .json()) }
}
