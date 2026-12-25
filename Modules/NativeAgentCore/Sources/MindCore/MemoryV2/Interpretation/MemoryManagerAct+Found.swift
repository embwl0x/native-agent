import DeskCore
import Foundation
import MacNerves
import PersistenceCore
// Blueprint: | `MemoryManagerAct+Found.swift` | Whether a turn's acts found something out: something it wrote down, sent or made that names a page or a file the same turn read outside the agent's own records |

extension MemoryManagerAct {
    package static func found(in acts: [Self], ownRecords root: URL) -> String? {
        let done = acts.flatMap { rows($0.record) }, own = root.standardizedFileURL.path + "/"
        let made = Set(done.flatMap(things).filter(\.changed).map(\.name))
        let read = Set(done.flatMap { outside($0, own: own, made: made) })
        guard !read.isEmpty else { return nil }
        return done.reversed().lazy.flatMap(written).first { text in read.contains { text.range(of: $0, options: .caseInsensitive) != nil } }
    }

    package static func ids(in acts: [Self]) -> [String] {
        acts.flatMap { rows($0.record) }.compactMap { $0["id"]?.stringValue }
    }

    private static func rows(_ record: JSONValue) -> [[String: JSONValue]] { rows(record, under: nil) }

    private static func rows(_ record: JSONValue, under action: JSONValue?) -> [[String: JSONValue]] {
        guard var row = record.objectValue else { return [] }
        row["action"] = row["action"] ?? action
        return [row] + (row["steps"]?.arrayValue ?? []).flatMap { rows($0, under: row["action"]) }
    }

    private static func things(_ row: [String: JSONValue]) -> [DeskThing] {
        witnessed(in: row).compactMap { DeskThing($0) }
    }

    static func went(_ row: [String: JSONValue]) -> Bool {
        let outcome = row["outcome"]?.objectValue ?? [:]
        if let came = ActCame(in: row) ?? ActCame(in: outcome) { return came.to == .done }
        return (outcome["status"] ?? .string("ok")) == .string("ok")
    }

    private static func written(_ row: [String: JSONValue]) -> [String] {
        guard went(row), let did = ActDid(in: row), [.kept, .sent, .changed].contains(did),
              AppActionBinding.declaredBinding(row["action"]?.stringValue ?? "")?.page != "agents" else { return [] }
        func texts(_ value: JSONValue) -> [String] {
            if let text = value.stringValue { return text.contains(where: \.isWhitespace) ? [text] : [] }
            return (value.arrayValue ?? value.objectValue.map { Array($0.values) } ?? []).flatMap(texts)
        }
        return row["target"].map(texts)?.sorted { $0.count > $1.count } ?? []
    }

    private static func outside(_ row: [String: JSONValue], own: String, made: Set<String>) -> [String] {
        guard went(row), let did = ActDid(in: row), [.looked, .changed].contains(did), !shell(row["action"]?.stringValue ?? ""),
              row["action"]?.stringValue?.hasPrefix("mind.") == false else { return [] }
        let files = things(row).filter { row["action"] != .string("files.list") && !made.contains($0.name) && !$0.absent && $0.name.hasPrefix("/") && !$0.name.hasPrefix(own) }
            .map { ($0.name as NSString).lastPathComponent }
        let sites = (row["target"]?.objectValue ?? [:]).values.compactMap(\.stringValue).filter { $0.contains("://") }
            .compactMap { URL(string: $0)?.host(percentEncoded: false) }.filter { $0.contains(".") }
            .map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
        return files + sites
    }
}
