import Foundation
// Blueprint: | `PartFace+Needs.swift` | A standing page's own line: the rows that need the user, found where they stand and named one or two at a time (one that only marks a standing fact and has nothing to press is not named; a section of one thing's values is named once, by its title), or its quiet words when none does; and where a line names such a row, for the door that makes the name a way there |

extension PartFace {
    public static func standing(title: String, line quiet: String?, sections: [Section]) -> PartFace {
        let needy = needing(sections)
        let named = needy.prefix(2).map(\.name)
        let line: String? = switch needy.count {
        case 0: quiet
        case 1: named[0] + " needs you."
        case 2: named[0] + " and " + named[1] + " need you."
        default: named[0] + ", " + named[1] + " and \(needy.count - 2) more need you."
        }
        return PartFace(title: title, line: line, sections: sections)
    }

    private static func needing(_ sections: [Section]) -> [(id: String, name: String)] {
        func needy(_ rows: [Row]) -> [Row] {
            rows.flatMap { asks($0) ? [$0] : needy($0.rows ?? []) }
        }
        func asks(_ row: Row) -> Bool {
            row.tone == .failed || row.tone == .attention
                && (row.actions?.isEmpty == false || row.control != nil || row.open != nil || row.expands == true || row.rows?.isEmpty == false)
        }
        return sections.flatMap { section in
            let rows = needy(section.rows).map { (id: $0.id, name: $0.title) }
            guard section.style == .values, let title = section.title, let first = rows.first else { return rows }
            return [(id: first.id, name: title)]
        }
    }

    public var needsInLine: [(row: String, range: Range<String.Index>)] {
        guard let line else { return [] }
        var from = line.startIndex
        var found: [(row: String, range: Range<String.Index>)] = []
        for need in Self.needing(sections) where !need.name.isEmpty {
            guard let range = line.range(of: need.name, range: from..<line.endIndex) else { continue }
            from = range.upperBound
            found.append((need.id, range))
        }
        return found
    }
}
