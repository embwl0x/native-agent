import Foundation
import GRDB
import PersistenceCore
// Blueprint: | `ExperienceStore+Owed.swift` | Queued writes as values; one storage refuses stays owed in `owed_writes.jsonl` and lands first; an unreadable journal holds every newer write durably behind it |

extension ExperienceStore {
    public enum Write: Codable, Sendable, Equatable {
        case begin(Experience, once: Bool = false)
        case append([Change], to: String, open: Bool = false)
        case require(String, evidence: Experience.Ref)
        case matter(String, ForPerson.Close)
        case repair(RepairOwed.Move)
        case flow(String, Flow.Mark)
    }

    struct OwedWrite: Codable, Sendable {
        let id: String
        let queue: String
        let writes: [Write]
        let cause: String
    }

    var owedURL: URL { path.deletingLastPathComponent().appendingPathComponent("owed_writes.jsonl") }

    func commit(_ writes: [Write], queue: String) {
        drainOwed()
        guard let entries = loadOwed() else {
            owe(writes, queue: queue, cause: "owed_writes.jsonl is unreadable, so the order of earlier writes is unknown")
            return
        }
        if let held = entries.last(where: { $0.queue == queue }) {
            owe(writes, queue: queue, cause: held.cause)
            return
        }
        do { try apply(writes) }
        catch let refused as LawError { Self.log("experience write refused: %@", refused.localizedDescription) }
        catch { owe(writes, queue: queue, cause: error.localizedDescription) }
    }

    func requireLandedWrites(queue: String) throws {
        guard let entries = loadOwed() else { throw PersistenceCoreError.ioFailure("Owed experience writes are unreadable.") }
        if let held = entries.last(where: { $0.queue == queue }) {
            throw PersistenceCoreError.ioFailure("The last record of this flow is still owed: " + held.cause)
        }
    }

    func drainOwed() {
        guard !drainingOwed, let entries = loadOwed(), !entries.isEmpty else { return }
        drainingOwed = true
        defer { drainingOwed = false }
        var kept: [OwedWrite] = [], held = Set<String>()
        for (index, entry) in entries.enumerated() {
            if held.contains(entry.queue) { kept.append(entry); continue }
            do { try apply(entry.writes) }
            catch let refused as LawError { Self.log("owed experience write refused: %@", refused.localizedDescription) }
            catch {
                if opened == nil || error is DatabaseError { kept += entries[index...]; break }
                held.insert(entry.queue)
                kept.append(entry)
            }
        }
        if kept.count != entries.count { saveOwed(kept) }
    }

    private func apply(_ writes: [Write]) throws {
        for write in writes {
            switch write {
            case .begin(let new, let once):
                if once, try experience(new.id) != nil { continue }
                try begin(new)
            case .append(let changes, let id, let open):
                guard open else { try append(changes, to: id); continue }
                guard let current = try experience(id) else { continue }
                let still = changes.filter { Self.stillOpen($0, in: current) }
                if !still.isEmpty { try append(still, to: id) }
            case .require(let id, let evidence):
                guard try experience(id)?.evidence.contains(evidence) == true else { throw LawError.unknown(id) }
            case .matter(let id, let close): try ForPerson.close(id, close, in: self)
            case .repair(let move): try RepairOwed.move(move, in: self)
            case .flow(let scope, let mark): try Flow.mark(scope, mark, in: self)
            }
        }
    }

    private static func stillOpen(_ change: Change, in current: Experience) -> Bool {
        switch change {
        case .outcome: current.outcome == nil
        case .obligation(let key, _, _, _), .letGo(let key, _): current.owes[key]?.phase.isSettled == false
        default: true
        }
    }

    private func owe(_ writes: [Write], queue: String, cause: String) {
        let entry = OwedWrite(id: UUID().uuidString.lowercased(), queue: queue, writes: writes, cause: cause)
        guard var entries = loadOwed() else { return hold(entry) }
        if entries.last(where: { $0.queue == queue })?.writes == writes { return }
        entries.append(entry)
        Self.log("experience write owed: %@", cause)
        saveOwed(entries)
    }

    private var heldURL: URL { path.deletingLastPathComponent().appendingPathComponent("owed_writes.held.jsonl") }

    private func hold(_ entry: OwedWrite) {
        do {
            if try Self.readOwed(heldURL)?.last(where: { $0.queue == entry.queue })?.writes == entry.writes { return }
            try DurableFiles.appendOwnedBytes(try Self.owedLines([entry]), to: heldURL, durable: true)
            Self.log("experience write held behind unreadable owed_writes.jsonl: %@", entry.cause)
        } catch {
            failed("A write waiting behind the unreadable experiences/owed_writes.jsonl could not be kept in owed_writes.held.jsonl and is lost: "
                + error.localizedDescription)
            Self.log("experience write lost behind unreadable owed_writes.jsonl: %@", error.localizedDescription)
        }
    }

    private func loadOwed() -> [OwedWrite]? {
        if let owedWrites { return owedWrites }
        let entries: [OwedWrite], held: [OwedWrite]?
        do {
            entries = try Self.readOwed(owedURL, whole: true) ?? []
            held = try Self.readOwed(heldURL)
        } catch {
            if !owedUnreadable {
                owedUnreadable = true
                failed("experiences/owed_writes.jsonl is unreadable, so the order of earlier writes is unknown; newer writes wait in "
                    + "owed_writes.held.jsonl until it reads again: " + error.localizedDescription)
                Self.log("owed experience writes unreadable: %@", error.localizedDescription)
            }
            return nil
        }
        owedUnreadable = false
        guard let held else {
            owedWrites = entries
            return entries
        }
        if saveOwed(entries + held) {
            do { try FileManager.default.removeItem(at: heldURL) } catch CocoaError.fileNoSuchFile {}
            catch { Self.log("owed_writes.held.jsonl landed in owed_writes.jsonl but stays: %@", error.localizedDescription) }
        }
        return entries + held
    }

    private static func readOwed(_ url: URL, whole: Bool = false) throws -> [OwedWrite]? {
        var data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
        if !whole, let last = data.last, last != 0x0A { data = data[..<(data.lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex)] }
        return try data.split(separator: 0x0A).map { try decoder.decode(OwedWrite.self, from: Data($0)) }
    }

    private static func owedLines(_ entries: [OwedWrite]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try entries.reduce(into: Data()) { $0 += try encoder.encode($1) + Data([0x0A]) }
    }

    @discardableResult
    private func saveOwed(_ entries: [OwedWrite]) -> Bool {
        owedWrites = entries
        do {
            if entries.isEmpty {
                do { try FileManager.default.removeItem(at: owedURL) } catch CocoaError.fileNoSuchFile {}
            } else {
                try DurableFiles.writeDataAtomicDurable(try Self.owedLines(entries), to: owedURL)
            }
            return true
        } catch {
            failed("Owed experience writes could not be saved: " + error.localizedDescription)
            Self.log("owed experience writes could not be saved: %@", error.localizedDescription)
            return false
        }
    }
}
