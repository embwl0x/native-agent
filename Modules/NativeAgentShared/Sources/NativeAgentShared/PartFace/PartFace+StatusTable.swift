import Foundation
// Blueprint: | `PartFace+StatusTable.swift` | A status table composition: optional column headers, rows of a label, a value and an optional status (a file path kept whole to 1024 characters, bound or given) (calm, trouble, or needsYou only while the row waits on the user), each row binding its own fields or the table taking its rows from one list in its reads (every field from that list, an element's missing key or wrong kind named with its row, a status that is not one of the three reported as a row's own is), which fields are stale, and its reading |

extension PartFace {
    public struct StatusTable: Codable, Sendable, Equatable {
        public enum Status: String, Codable, Sendable, CaseIterable {
            case calm, trouble, needsYou

            public var words: String {
                switch self {
                case .calm: "calm"
                case .trouble: "trouble"
                case .needsYou: "needs you"
                }
            }

            public var title: String {
                switch self {
                case .calm: "Calm"
                case .trouble: "Trouble"
                case .needsYou: "Needs you"
                }
            }
        }

        public struct Row: Codable, Sendable, Equatable {
            public var label: String?
            public var value: Value?
            public var status: Status?
            public var bind: [String: String]?
            public var stale: [String: String]?
            public var about: String?
            public var named: [Named]?

            public init(label: String? = nil, value: Value? = nil, status: Status? = nil, bind: [String: String]? = nil,
                        stale: [String: String]? = nil) {
                self.label = label; self.value = value; self.status = status; self.bind = bind; self.stale = stale
            }

            public var figure: String? { PartFace.figure(value, digits: nil) }

            func bound(_ binder: inout Binder) -> Row {
                guard let bind, !bind.isEmpty else { return self }
                var drawn = self
                if let path = bind["label"] {
                    let given = binder.one("label", path)
                    drawn.label = StatusTable.label(&binder, path, from: given)
                }
                if let path = bind["value"] {
                    let given = binder.one("value", path)
                    drawn.value = StatusTable.cell(&binder, path, from: given)
                }
                if let path = bind["status"] {
                    let given = binder.one("status", path)
                    drawn.status = StatusTable.status(given, path: path, binder: &binder)
                }
                drawn.stale = binder.freshness()
                return drawn
            }
        }

        public static let binds: Set<String> = ["label", "value", "status"]
        public static let fields: Set<String> = ["columns", "rows", "bind"]
        public static let columnLimit = 40
        public static let rowFields: Set<String> = ["label", "value", "status", "bind", "about"]
        public static let rowLimit = 40
        public static let wordLimit = 80
        public static let pathLimit = 1024
        public static let shape = "A status table is {kind:\"table\", key, table:{columns?:[label header, value header?], "
            + "rows?:[{label, value?, status?, about?, bind?:{label?, value?, status?}}], bind?:{label?, value?, status?}}}: columns heads its "
            + "label and value columns (one line each, at most 40 characters; a unit belongs there, \"CPU %\"); at most 40 rows, each a "
            + "label and its value (one line each, a value at most \(Stat.valueLimit) characters; a path, which may run to 1024, draws as its file's "
            + "name); "
            + "status is calm (it is fine), trouble (a warning or an error) or needsYou (only while it waits on the user). A row binds its "
            + "own fields to one value each; or, in place of rows, the table's bind takes its rows from one list with [], every field "
            + "from that same list and its label among them (bind:{label:\"reads.disks.value[].name\", value:\"reads.disks.value[].free\"}), "
            + "its first 40 elements. E.g. {kind:\"table\", key:\"health\", "
            + "table:{rows:[{label:\"Network\", value:\"Up\", status:\"calm\"}, {label:\"Battery\", bind:{value:\"reads.power.value.percent\"}}]}}."

        public var columns: [String]?
        public var rows: [Row]?
        public var bind: [String: String]?
        public var stale: [String: String]?

        public init(columns: [String]? = nil, rows: [Row]? = nil, bind: [String: String]? = nil, stale: [String: String]? = nil) {
            self.columns = columns; self.rows = rows; self.bind = bind; self.stale = stale
        }

        static func status(_ value: Value?, path: String, binder: inout Binder) -> Status? {
            guard let value else { return nil }
            guard let status = value.stringValue.flatMap(Status.init(rawValue:)) else {
                binder.missed("status", path, "the value there is not calm, trouble or needsYou, so the row shows no status")
                return nil
            }
            return status
        }

        public static func isPath(_ text: String) -> Bool {
            (text.hasPrefix("/") || text.hasPrefix("~/")) && !text.contains(where: \.isNewline)
        }

        static func label(_ binder: inout Binder, _ path: String, from value: Value?) -> String? {
            binder.words("label", path, from: value, limit: value?.stringValue.map(isPath) == true ? pathLimit : wordLimit)
        }

        static func cell(_ binder: inout Binder, _ path: String, from value: Value?) -> Value? {
            guard let text = value?.stringValue, isPath(text) else { return binder.figure("value", path, from: value) }
            return binder.words("value", path, from: value, limit: pathLimit).map(Value.string)
        }

        func bound(_ binder: inout Binder) -> StatusTable {
            var drawn = self
            let place = binder.place
            if let bind, !bind.isEmpty {
                var rows: [Row] = []
                for (index, given) in (binder.rows(bind, limit: Self.rowLimit) ?? []).enumerated() {
                    binder.at(place + " row \(index + 1)")
                    var row = Row()
                    row.label = Self.label(&binder, bind["label"] ?? "", from: given["label"])
                    row.value = Self.cell(&binder, bind["value"] ?? "", from: given["value"])
                    row.status = Self.status(given["status"], path: bind["status"] ?? "", binder: &binder)
                    rows.append(row)
                }
                binder.at(place)
                drawn.rows = rows
                drawn.stale = binder.freshness()
                return drawn
            }
            var settled: [Row] = []
            for (index, row) in (rows ?? []).enumerated() {
                binder.at(place + " row \(index + 1)")
                settled.append(row.bound(&binder))
            }
            binder.at(place)
            drawn.rows = settled
            return drawn
        }

        public var reading: [String] {
            let rows = self.rows ?? []
            var lines = ["Status table · " + (rows.isEmpty ? "no rows" : rows.count == 1 ? "1 row" : "\(rows.count) rows")
                + (columns.map { " under " + $0.joined(separator: " · ") } ?? "")
                + (PartFace.asOf(stale).map { " (" + $0 + ")" } ?? "")]
            for row in rows {
                let notes = [row.status?.words, PartFace.asOf(row.stale)].compactMap { $0 }
                lines.append("- " + (row.label ?? "no label") + ": " + (row.figure ?? "no value")
                    + (notes.isEmpty ? "" : " (" + notes.joined(separator: "; ") + ")"))
            }
            return lines
        }
    }
}
