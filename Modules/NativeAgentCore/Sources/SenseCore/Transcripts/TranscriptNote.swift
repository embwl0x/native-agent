import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TranscriptNote.swift` | `TranscriptNote`: what is learned about a saved row after it was saved, as a line of its own: a merge patch on the row it names (null takes a field away), that row gone, or a whole row standing in an earlier place (`after`) or in the one it takes over from. `TranscriptLay`: how notes lie on a file's lines, the one rule for every reader: a note lies on the rows of its name written before it, the latest on a field wins, and a row placed after another stands right behind it |

package struct TranscriptNote: Sendable {
    package let over: String?
    package let patch: [String: JSONValue]
    package let gone: Bool
    package let after: String?
    package let row: [String: JSONValue]?

    package init(over id: String, patch: [String: JSONValue]) {
        (over, self.patch, gone, after, row) = (id, patch, false, nil, nil)
    }

    package init(_ row: [String: JSONValue], after: String? = nil, insteadOf id: String? = nil) {
        (over, patch, gone, self.after, self.row) = (id, [:], id != nil, after, row)
    }

    package init?(_ line: [String: JSONValue]) {
        guard line["role"] == nil else { return nil }
        over = line["over"]?.stringValue
        row = line["row"]?.objectValue
        guard over != nil || row != nil else { return nil }
        patch = line["patch"]?.objectValue ?? [:]
        gone = line["gone"] == .bool(true)
        after = line["after"]?.stringValue
    }

    package var line: JSONValue {
        var line: [String: JSONValue] = [:]
        line["over"] = over.map(JSONValue.string)
        line["patch"] = patch.isEmpty ? nil : .object(patch)
        line["gone"] = gone ? .bool(true) : nil
        line["after"] = after.map(JSONValue.string)
        line["row"] = row.map(JSONValue.object)
        return .object(line)
    }

    package static func laid(_ patch: [String: JSONValue], over fields: [String: JSONValue]) -> [String: JSONValue] {
        patch.reduce(into: fields) { fields, change in
            switch change.value {
            case .null: fields[change.key] = nil
            case .object(let patch): fields[change.key] = .object(laid(patch, over: fields[change.key]?.objectValue ?? [:]))
            case let value: fields[change.key] = value
            }
        }
    }

    package static func patch(from old: [String: JSONValue], to new: [String: JSONValue]) -> [String: JSONValue] {
        var patch: [String: JSONValue] = [:]
        for (key, value) in new where value != .null && old[key] != value {
            guard case .object(let now) = value, case .object(let before)? = old[key] else {
                patch[key] = value
                continue
            }
            let within = Self.patch(from: before, to: now)
            if !within.isEmpty { patch[key] = .object(within) }
        }
        for (key, value) in old where value != .null && (new[key] ?? .null) == .null { patch[key] = .null }
        return patch
    }
}

package enum TranscriptLay {
    package struct Line: Sendable {
        let id: String?
        let over: String?
        let after: String?
        let gone: Bool
        let patches: Bool
        let bears: Bool

        package init(row id: String?) {
            (self.id, over, after, gone, patches, bears) = (id, nil, nil, false, false, true)
        }

        package init(_ note: TranscriptNote) {
            (id, over, after) = (note.row.flatMap(ContactThread.identity), note.over, note.after)
            (gone, patches, bears) = (note.gone, !note.patch.isEmpty, note.row != nil)
        }
    }

    package struct Row: Sendable {
        package let line: Int
        package let under: Int
        package let notes: [Int]
    }

    package static func rows(_ lines: [Line], whole: Bool = true) -> [Row] {
        var named: Set<String> = [], isNoted = false
        for line in lines where line.over != nil || line.after != nil || !line.bears {
            named.formUnion([line.over, line.after].compactMap { $0 })
            isNoted = true
        }
        guard isNoted else { return lines.indices.map { Row(line: $0, under: $0, notes: []) } }
        var places: [String: [Int]] = [:], notes: [Int: [Int]] = [:], gone: Set<Int> = []
        var behind: [Int: [Int]] = [:], first: [Int] = [], standing: [Int] = []
        for (at, line) in lines.enumerated() {
            for row in line.over.flatMap({ places[$0] }) ?? [] {
                if line.gone { gone.insert(row) }
                if line.patches { notes[row, default: []].append(at) }
            }
            guard line.bears else { continue }
            switch line.after {
            case nil: standing.append(at)
            case ""?: if whole { first.append(at) }
            case let after?:
                if let place = places[after]?.last { behind[place, default: []].append(at) } else if whole { standing.append(at) }
            }
            if let id = line.id, named.contains(id) { places[id, default: []].append(at) }
        }
        var rows: [Row] = []
        func stand(_ line: Int, under place: Int) {
            if !gone.contains(line) { rows.append(Row(line: line, under: place, notes: notes[line] ?? [])) }
            for next in (behind[line] ?? []).reversed() { stand(next, under: place) }
        }
        for line in first.reversed() { stand(line, under: 0) }
        for line in standing { stand(line, under: line) }
        return rows
    }
}
