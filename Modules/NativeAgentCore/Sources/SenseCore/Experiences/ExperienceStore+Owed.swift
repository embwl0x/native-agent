import Foundation
import GRDB
import PersistenceCore
// Blueprint: | `ExperienceStore+Owed.swift` | Ordered writes, appended durably for replay or held in memory with a visible gap until saved, and the exact debt a copy needs |

extension ExperienceStore {
    public enum Write: Codable, Sendable, Equatable {
        case begin(Experience, once: Bool = false)
        case answer(Answer)
        case append([Change], to: String, open: Bool = false)
        case require(String, evidence: Experience.Ref)
        case matter(String, ForPerson.Close)
        case flow(String, Flow.Mark)

        static func queues(_ owner: String, _ writes: [Write]) -> [String] {
            var ids = [owner]
            for case .answer(let answer) in writes { ids.append(answer.birth.id) }
            return ids
        }
    }

    struct OwedWrite: Encodable, Equatable, Sendable {
        let id: String
        let queue: String
        let writes: [Write]
        let cause: String
        var queues: [String] { Write.queues(queue, writes) }
    }

    private struct SavedOwedWrite: Decodable {
        struct Move: Decodable {
            private enum Gone: String, CodingKey { case repair }
            let write: Write?

            init(from decoder: any Decoder) throws {
                write = try decoder.container(keyedBy: Gone.self).contains(.repair) ? nil : Write(from: decoder)
            }
        }
        let id: String, queue: String, writes: [Move], cause: String
        var owed: OwedWrite { OwedWrite(id: id, queue: queue, writes: writes.compactMap(\.write), cause: cause) }
    }

    var owedURL: URL { path.deletingLastPathComponent().appendingPathComponent("owed_writes.jsonl") }

    func commit(_ writes: [Write], queue: String) {
        drainOwed()
        guard let entries = pendingWrites else {
            enqueue(writes, queue: queue, cause: "The order of earlier experience writes is unknown.")
            return
        }
        if !entries.isEmpty {
            let queues = Set(Write.queues(queue, writes))
            if let held = entries.last(where: { !queues.isDisjoint(with: $0.queues) }) {
                enqueue(writes, queue: queue, cause: held.cause)
                return
            }
        }
        do { try apply(writes) }
        catch let refused as LawError { Self.log("experience write refused: %@", refused.localizedDescription) }
        catch { enqueue(writes, queue: queue, cause: error.localizedDescription) }
    }

    func requireLandedWrites(queue: String) throws {
        guard let entries = loadOwed() else { throw PersistenceCoreError.ioFailure("Owed experience writes are unreadable.") }
        if let held = entries.last(where: { $0.queues.contains(queue) }) {
            throw PersistenceCoreError.ioFailure("An earlier experience write is still owed: " + held.cause)
        }
    }

    func drainOwed() {
        guard !drainingOwed else { return }
        drainingOwed = true
        defer { drainingOwed = false }
        guard let entries = loadOwed() else { return }
        guard !entries.isEmpty || needsCompaction else { return }
        var kept: [OwedWrite] = [], held = Set<String>()
        for (index, entry) in entries.enumerated() {
            let queues = entry.queues
            if !held.isDisjoint(with: queues) {
                held.formUnion(queues)
                kept.append(entry)
                continue
            }
            do { try apply(entry.writes) }
            catch let refused as LawError { Self.log("owed experience write refused: %@", refused.localizedDescription) }
            catch {
                if opened == nil || error is DatabaseError { kept += entries[index...]; break }
                held.formUnion(queues)
                kept.append(entry)
            }
        }
        if kept.count != entries.count || needsCompaction {
            owedWrites = kept
            volatile.removeAll()
            needsCompaction = true
            do {
                try replace(kept)
                needsCompaction = false
                reportDebt(nil)
            } catch { reportDebt("I couldn’t finish saving the remaining experience writes. " + error.localizedDescription) }
        } else if !volatile.isEmpty {
            persist()
        }
    }

    private func apply(_ writes: [Write]) throws {
        for write in writes {
            switch write {
            case .answer(let answer): try settleAnswer(answer)
            case .begin(let new, let once):
                if once, try standing(new.id) != nil { continue }
                try begin(new)
            case .append(let changes, let id, let open):
                guard open else { try append(changes, to: id); continue }
                guard let current = try standing(id) else { continue }
                let still = changes.filter { Self.stillOpen($0, in: current) }
                if !still.isEmpty { try append(still, to: id) }
            case .require(let id, let evidence):
                guard try standing(id)?.evidence.contains(evidence) == true else { throw LawError.unknown(id) }
            case .matter(let id, let close): try ForPerson.close(id, close, in: self)
            case .flow(let scope, let mark): try Flow.mark(scope, mark, in: self)
            }
        }
    }

    static func stillOpen(_ change: Change, in current: Experience) -> Bool {
        switch change {
        case .outcome: current.outcome == nil
        case .obligation(let key, _, _, _, _), .letGo(let key, _): current.owes[key]?.phase.isSettled == false
        default: true
        }
    }

    func owe(_ writes: [Write], queue: String, cause: String) {
        _ = loadOwed()
        enqueue(writes, queue: queue, cause: cause)
    }

    private func enqueue(_ writes: [Write], queue: String, cause: String) {
        if (pendingWrites ?? volatile).last(where: { $0.queue == queue })?.writes == writes { return }
        volatile.append(OwedWrite(id: UUID().uuidString.lowercased(), queue: queue, writes: writes, cause: cause))
        Self.log("experience write owed: %@", cause)
        persist()
    }

    private var heldURL: URL { path.deletingLastPathComponent().appendingPathComponent("owed_writes.held.jsonl") }

    private var pendingWrites: [OwedWrite]? {
        guard let owedWrites else { return nil }
        return volatile.isEmpty ? owedWrites : owedWrites + volatile
    }

    private static func missing(_ newer: [OwedWrite], after saved: [OwedWrite]) throws -> [OwedWrite] {
        var known: [String: OwedWrite] = [:]
        for entry in saved { known[entry.id] = entry }
        return try newer.filter { entry in
            if let old = known[entry.id] {
                guard old == entry else { throw CocoaError(.fileReadCorruptFile) }
                return false
            }
            known[entry.id] = entry
            return true
        }
    }

    private func persist() {
        guard !volatile.isEmpty else { return }
        let url = owedWrites == nil ? heldURL : owedURL
        do {
            var pending = volatile
            if owedWrites == nil || owedGap != nil {
                let disk = try Self.readOwed(url) ?? []
                if let owedWrites, !needsCompaction, !disk.starts(with: owedWrites) { throw CocoaError(.fileReadCorruptFile) }
                pending = try Self.missing(volatile, after: disk)
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try DurableFiles.appendOwnedBytes(try Self.owedLines(pending), to: url, durable: true)
            owedWrites?.append(contentsOf: volatile)
            volatile.removeAll()
            if owedWrites != nil, !needsCompaction { reportDebt(nil) }
            if owedWrites == nil, let cause = unreadableJournal { reportDebt(cause) }
        } catch {
            reportDebt("I still have experience writes only in memory. I couldn’t save them in \(url.lastPathComponent). " + error.localizedDescription)
        }
    }

    private func loadOwed() -> [OwedWrite]? {
        if let pendingWrites { return pendingWrites }
        do {
            var entries = try Self.readOwed(owedURL) ?? []
            if let held = try Self.readOwed(heldURL) {
                entries += try Self.missing(held, after: entries)
                try replace(entries)
                try FileManager.default.removeItem(at: heldURL)
                try DurableFiles.syncDirectory(heldURL.deletingLastPathComponent())
            }
            if !volatile.isEmpty {
                let missing = try Self.missing(volatile, after: entries)
                needsCompaction = missing.count != volatile.count
                volatile = missing
            } else { reportDebt(nil) }
            unreadableJournal = nil
            owedWrites = entries
            return pendingWrites
        } catch {
            unreadableJournal = "I couldn’t read or join the owed experience writes. New writes wait in owed_writes.held.jsonl. " + error.localizedDescription
            if volatile.isEmpty { reportDebt(unreadableJournal) }
            else { persist() }
            return nil
        }
    }

    private static func bytes(_ url: URL) throws -> Data? {
        do { return try DurableFiles.openRegularFeed(url).readToEnd() ?? Data() }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private static func readOwed(_ url: URL) throws -> [OwedWrite]? {
        guard let data = try bytes(url) else { return nil }
        var entries: [OwedWrite] = [], sound = Data(), damaged = 0
        for line in data.split(separator: 10) {
            do {
                entries.append(try decoder.decode(SavedOwedWrite.self, from: Data(line)).owed)
                sound += line + [10]
            } catch { damaged += 1 }
        }
        if damaged > 0 {
            try DurableFiles.writeDataAtomicDurable(sound, to: url, replacingDamaged: true)
            Self.log("%d unreadable line(s) of %@ are kept in a damaged copy beside it; the rest goes on", damaged, url.lastPathComponent)
        }
        return entries
    }

    private static func owedLines(_ entries: [OwedWrite]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try entries.reduce(into: Data()) { $0 += try encoder.encode($1) + Data([0x0A]) }
    }

    private func replace(_ entries: [OwedWrite]) throws {
        if entries.isEmpty {
            do { try FileManager.default.removeItem(at: owedURL) } catch CocoaError.fileNoSuchFile {}
            try DurableFiles.syncDirectory(owedURL.deletingLastPathComponent())
        } else {
            try DurableFiles.writeDataAtomicDurable(try Self.owedLines(entries), to: owedURL)
        }
    }

    func replayFiles() throws -> [String: Data] {
        drainOwed()
        guard let owedWrites, volatile.isEmpty, !needsCompaction, owedGap == nil else {
            throw PersistenceCoreError.ioFailure(owedGap ?? "I still have experience writes only in memory.")
        }
        var files: [String: Data] = [:]
        var saved: [OwedWrite] = []
        for url in [owedURL, heldURL] {
            guard let bytes = try Self.bytes(url) else { continue }
            saved += try bytes.split(separator: 10).map { try Self.decoder.decode(SavedOwedWrite.self, from: Data($0)).owed }
            files["experiences/" + url.lastPathComponent] = bytes
        }
        guard saved == owedWrites else { throw PersistenceCoreError.ioFailure("The saved experience writes changed before I could copy them.") }
        return files
    }
}
