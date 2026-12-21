import Foundation
import Synchronization
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `AgentScreen+Names.swift` | Persist workspace slugs and stable numbers, resolving item aliases once per page and retaining titles with their numbers |

extension AgentScreen {
    struct NameBook: Codable, Equatable {
        struct Slug: Codable, Equatable { var id: String; var name: String }
        var slugs: [String: Slug] = [:]
        var numbers: [String: [String: Int]] = [:]
        var next: [String: Int] = [:]
        var titles: [String: String]? = nil

        mutating func slug(id: String, name: String) -> String {
            if let (key, entry) = slugs.first(where: { $0.value.id == id }) {
                if entry.name != name { slugs[key]?.name = name }
                return key
            }
            var base = String(name.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" })
            while base.contains("--") { base = base.replacingOccurrences(of: "--", with: "-") }
            base = base.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if base.isEmpty { base = "agent" }
            var candidate = base, suffix = 2
            while slugs[candidate] != nil || AgentScreen.reserved.contains(candidate) {
                candidate = base + "-\(suffix)"; suffix += 1
            }
            slugs[candidate] = .init(id: id, name: name)
            return candidate
        }

        func validate() throws {
            for (kind, counter) in next where counter < 1 {
                throw NameFailure("Invalid next counter for \(kind): \(counter)")
            }
            for (kind, row) in numbers {
                guard let counter = next[kind], row.values.allSatisfy({ $0 > 0 && $0 < counter }),
                      Set(row.values).count == row.count else {
                    throw NameFailure("Invalid or duplicate retained numbers for \(kind)")
                }
            }
            guard Set(slugs.values.map(\.id)).count == slugs.count,
                  slugs.allSatisfy({ !$0.key.isEmpty && !$0.value.id.isEmpty }) else {
                throw NameFailure("Invalid or duplicate retained contact names")
            }
        }

        private mutating func allocate(_ kind: String, id: String) throws -> Int {
            let n = next[kind] ?? 1
            let (following, overflow) = n.addingReportingOverflow(1)
            guard n > 0, !overflow else { throw NameFailure("The \(kind) name counter is exhausted") }
            numbers[kind, default: [:]][id] = n
            next[kind] = following
            return n
        }

        private mutating func setTitle(_ title: String, kind: String, number: Int) {
            let key = kind + ":" + String(number)
            guard titles?[key] != title else { return }
            if titles == nil { titles = [:] }
            titles?[key] = title
        }

        mutating func number(_ kind: String, id: String, title: String? = nil, existing: () -> Set<String>) throws -> Int {
            if kind.hasPrefix("item.") { return try itemNumbers([(kind, id, title)], existing: existing)[0] }
            if let n = numbers[kind]?[id] {
                if let title { setTitle(title, kind: kind, number: n) }
                return n
            }
            let n = try allocate(kind, id: id)
            if let title { setTitle(title, kind: kind, number: n) }
            if let row = numbers[kind], row.count > 200 {
                let keep = existing().union([id])
                numbers[kind] = row.filter { entry in
                    entry.value > n - 200 || keep.contains(entry.key) || (AgentScreen.recordIdentity(entry.key).map { keep.contains($0) } == true)
                }
            }
            return n
        }

        mutating func itemNumbers(_ items: [(kind: String, id: String, title: String?)], existing: () -> Set<String> = { [] }) throws -> [Int] {
            var identities: [String: String] = [:]
            func identity(_ key: String) -> String {
                if let found = identities[key] { return found }
                let locator = AgentScreen.recordIdentity(key) ?? key
                identities[key] = locator
                return locator
            }
            var aliases: [String: [String: [Int]]] = [:]
            var pinned: [String: Set<Int>] = [:]
            var latest: [String: Int] = [:]
            let result = try items.map { item -> Int in
                let (kind, id, title) = item
                if aliases[kind] == nil {
                    var row: [String: [Int]] = [:]
                    for (key, n) in numbers[kind] ?? [:] { row[identity(key), default: []].append(n) }
                    aliases[kind] = row
                }
                let locator = identity(id)
                var matches = aliases[kind]?[locator] ?? []
                let n: Int
                if let retained = numbers[kind]?[id] ?? matches.min() { n = retained }
                else {
                    n = try allocate(kind, id: id)
                    matches = [n]
                    aliases[kind]?[locator] = matches
                    latest[kind] = n
                }
                pinned[kind, default: []].formUnion(matches)
                if let title {
                    for alias in matches { setTitle(title, kind: kind, number: alias) }
                }
                return n
            }
            for (kind, n) in latest {
                guard let row = numbers[kind], row.count > 200 else { continue }
                let keep = existing()
                numbers[kind] = row.filter { key, number in
                    number > n - 200 || pinned[kind]?.contains(number) == true || keep.contains(key) || keep.contains(identity(key))
                }
            }
            return result
        }

        mutating func retireItemTitles() {
            guard let saved = titles else { return }
            let live = numbers.filter { $0.key.hasPrefix("item.") }.mapValues { Set($0.values) }
            for key in saved.keys where key.hasPrefix("item.") {
                guard let split = key.lastIndex(of: ":"), let n = Int(key[key.index(after: split)...]), n > 0 else { continue }
                let kind = String(key[..<split])
                guard key == kind + ":" + String(n), let retained = live[kind], let counter = next[kind],
                      n < counter, !retained.contains(n) else { continue }
                titles?.removeValue(forKey: key)
            }
        }

        func id(_ kind: String, _ n: Int) -> String? { numbers[kind]?.first { $0.value == n }?.key }
    }

    static let namesLock = Mutex(())

    struct NameFailure: LocalizedError {
        let errorDescription: String?
        init(_ detail: String) { errorDescription = detail }
    }

    static func nameFailure(_ error: Error) -> String {
        let typed = error as? ToolFailureError
        return readFailure(error, reason: "workspace_source_unavailable", remedy: Repair.remedy(owner: typed?.owner ?? "Workspace source",
            nextCall: typed?.nextCall.flatMap { RepairDebt.readCall($0).value }, tap: typed?.tap,
            instruction: typed?.instruction
                ?? "Preserve saved bytes and repair the reported source's read/write access before continuing; do not repeat completed work."))
    }

    static func withNames<T: Sendable>(workspace: WorkspaceOperation, _ dataRoot: URL, _ body: (inout NameBook) throws -> T) throws -> T {
        let url = namesPath(dataRoot)
        return try namesLock.withLock { _ in
            let key = namesMemoKey(dataRoot)
            let old = try AgentMemo.shared.cached(key, stamp: [stamp(url)]) {
                do { return try decodeNames(Data(contentsOf: url)) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile { return NameBook() }
                catch { throw namesRepairFailure(url, error) }
            }
            var book = old
            let result = try body(&book)
            if book != old, !workspace.previewing {
                book.retireItemTitles()
                do {
                    try DurableFiles.writeDataAtomicDurable(encodeNames(book), to: url)
                    AgentMemo.shared.put(key, book, stamp: [stamp(url)])
                } catch { nativeLog("Workspace names could not be saved: %@", error.localizedDescription); throw error }
            }
            return result
        }
    }

    static func namesPath(_ root: URL) -> URL { root.appendingPathComponent("her_screen/names.json") }
    static func namesMemoKey(_ root: URL) -> String { root.standardizedFileURL.path + "\u{0}names" }

    static func decodeNames(_ data: Data) throws -> NameBook {
        let book = try JSONDecoder().decode(NameBook.self, from: data)
        try book.validate()
        return book
    }

    static func encodeNames(_ book: NameBook) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(book)
    }

    static let placeNames = AppDoorNames.places
}
