import Foundation
import Synchronization
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `AgentScreen+Names.swift` | Persist durable workspace slugs and stable numbering |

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

        mutating func number(_ kind: String, id: String, title: String? = nil, existing: () -> Set<String>) throws -> Int {
            func retainedNumber() -> Int? {
                if let n = numbers[kind]?[id] { return n }
                guard kind.hasPrefix("item."), let locator = AgentScreen.recordIdentity(id) else { return nil }
                return numbers[kind]?.filter { AgentScreen.recordIdentity($0.key) == locator }.map(\.value).min()
            }
            if let n = retainedNumber() {
                if let title {
                    titles = titles ?? [:]
                    titles?[kind + ":" + String(n)] = title
                    if let locator = AgentScreen.recordIdentity(id) {
                        for (key, alias) in numbers[kind] ?? [:] where AgentScreen.recordIdentity(key) == locator {
                            titles?[kind + ":" + String(alias)] = title
                        }
                    }
                }
                return n
            }
            let n = next[kind] ?? 1
            let (following, overflow) = n.addingReportingOverflow(1)
            guard n > 0, !overflow else { throw NameFailure("The \(kind) name counter is exhausted") }
            numbers[kind, default: [:]][id] = n
            next[kind] = following
            if let title { titles = titles ?? [:]; titles?[kind + ":" + String(n)] = title }
            if let row = numbers[kind], row.count > 200 {
                let keep = existing().union([id])
                numbers[kind] = row.filter { entry in
                    entry.value > n - 200 || keep.contains(entry.key) || (AgentScreen.recordIdentity(entry.key).map { keep.contains($0) } == true)
                }
            }
            return n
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
