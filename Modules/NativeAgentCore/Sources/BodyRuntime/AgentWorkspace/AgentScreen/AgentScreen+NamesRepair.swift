import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentScreen+NamesRepair.swift` | Recover readable workspace names under the name book's lock |

extension AgentScreen {
    static let namesRepairAction = "workspace.repair_names"

    static func namesRepairFailure(_ url: URL, _ error: Error) -> ToolFailureError {
        let words = "Workspace names are unavailable: \(error.localizedDescription). Call \(namesRepairAction) to recover readable names."
        return ToolFailureError(words, effects: .none, owner: url.path,
            nextCall: ToolFailureError.call("app", ["action": .string(namesRepairAction)]), instruction: words)
    }

    static func repairNames(dataRoot: URL) throws -> JSONValue {
        let url = namesPath(dataRoot)
        return try namesLock.withLock { _ in
            let bytes: Data
            do { bytes = try Data(contentsOf: url) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return .object(["status": .string("ok"), "effects": .string("none"),
                    "detail": .string("There is no saved workspace name book.")])
            }
            if (try? decodeNames(bytes)) != nil {
                return .object(["status": .string("ok"), "effects": .string("none"),
                    "detail": .string("Saved workspace names read cleanly.")])
            }
            guard let fields = (try? JSONValue.parse(bytes))?.objectValue else {
                let archive = try DurableFiles.preserveDamagedFile(at: url)
                return .object(["status": .string("refused"), "effects": .string("occurred"),
                    "preserved": .string(archive.path), "set_aside": .array([.string(url.lastPathComponent)]),
                    "detail": .string("The saved object has no readable record boundaries. The original name book was kept in place.")])
            }
            let (book, rejected, unsafeCounters) = recoverNames(fields)
            let archive = try DurableFiles.preserveDamagedFile(at: url)
            if !unsafeCounters.isEmpty {
                return .object(["status": .string("refused"), "effects": .string("occurred"), "preserved": .string(archive.path),
                    "damaged": .array(Set(rejected + unsafeCounters).sorted().map(JSONValue.string)),
                    "detail": .string("The saved counters cannot establish which numbers were already assigned. The original name book was kept in place.")])
            }
            try book.validate()
            try DurableFiles.writeDataAtomicDurable(encodeNames(book), to: url)
            let checked = try decodeNames(Data(contentsOf: url))
            AgentMemo.shared.put(namesMemoKey(dataRoot), checked, stamp: [stamp(url)])
            return .object(["status": .string("ok"), "effects": .string("occurred"),
                "preserved": .string(archive.path), "set_aside": .array(rejected.sorted().map(JSONValue.string))])
        }
    }

    private static func recoverNames(_ fields: [String: JSONValue]) -> (NameBook, [String], [String]) {
        var book = NameBook()
        var rejected: [String] = []
        var unsafeCounters: [String] = []
        func section(_ name: String) -> [String: JSONValue] {
            guard let value = fields[name], value != .null || name != "titles" else { return [:] }
            guard let rows = value.objectValue else { rejected.append(name); return [:] }
            return rows
        }

        let slugRows = section("slugs")
        let slugs = slugRows.filter { !$0.key.isEmpty }.compactMapValues { value -> NameBook.Slug? in
            guard let id = value.objectValue?["id"]?.stringValue, !id.isEmpty,
                  let name = value.objectValue?["name"]?.stringValue else { return nil }
            return .init(id: id, name: name)
        }
        let slugIDs = Dictionary(grouping: slugs.values, by: \.id)
        for key in slugRows.keys {
            if let slug = slugs[key], slugIDs[slug.id]?.count == 1 { book.slugs[key] = slug }
            else { rejected.append("slugs.\(key)") }
        }
        let counters = fields["next"]?.objectValue
        if counters == nil { unsafeCounters.append("next") }
        for (kind, value) in counters ?? [:] {
            if case .int(let raw) = value, let counter = Int(exactly: raw), counter > 0 { book.next[kind] = counter }
            else { unsafeCounters.append("next.\(kind)") }
        }
        for (kind, value) in section("numbers") {
            let counter = book.next[kind]
            if counter == nil { unsafeCounters.append("next.\(kind)") }
            guard let rows = value.objectValue else { rejected.append("numbers.\(kind)"); continue }
            let numbers = rows.compactMapValues { value -> Int? in
                guard case .int(let raw) = value, let number = Int(exactly: raw), number > 0 else { return nil }
                return number
            }
            let groups = Dictionary(grouping: numbers.values, by: { $0 })
            if let counter, numbers.values.contains(where: { $0 >= counter }) { unsafeCounters.append("next.\(kind)") }
            book.numbers[kind] = numbers.filter { groups[$0.value]?.count == 1 }
            for key in rows.keys where book.numbers[kind]?[key] == nil { rejected.append("numbers.\(kind).\(key)") }
        }
        if fields["titles"] != nil, fields["titles"] != .null {
            let titles = section("titles")
            book.titles = titles.compactMapValues(\.stringValue)
            for key in titles.keys where book.titles?[key] == nil { rejected.append("titles.\(key)") }
        }
        return (book, rejected, unsafeCounters)
    }
}
