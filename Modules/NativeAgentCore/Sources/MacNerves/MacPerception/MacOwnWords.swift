import Foundation
import NativeAgentShared
// Blueprint: | `MacOwnWords.swift` | What tells look-alikes apart: for each member, the nearest text that only its own group holds, from the accessibility paths alone; handles bind it and choices say it |

enum MacOwnWords {
    static func nearest(to members: [(path: [Int], name: String?)], inPathOrder named: [(path: [Int], text: String)]) -> [String?] {
        func shared(_ lhs: [Int], _ rhs: [Int]) -> Int { zip(lhs, rhs).prefix { $0 == $1 }.count }
        func words(_ text: String) -> String { TextNormalization.lowercasedWithCollapsedWhitespace(text) }
        let order = members.indices.sorted { members[$0].path.lexicographicallyPrecedes(members[$1].path) }
        var groups: [[(depth: Int, text: String, key: String)]] = Array(repeating: [], count: members.count)
        for (place, member) in order.enumerated() {
            let path = members[member].path
            let nearestRival = max(place > 0 ? shared(path, members[order[place - 1]].path) : 0,
                place + 1 < order.count ? shared(path, members[order[place + 1]].path) : 0)
            let root = Array(path.prefix(nearestRival + 1))
            guard root.count < path.count else { continue }
            let own = words(members[member].name ?? "")
            var low = 0, high = named.count
            while low < high {
                let middle = (low + high) / 2
                if named[middle].path.lexicographicallyPrecedes(root) { low = middle + 1 } else { high = middle }
            }
            for row in named[low...].prefix(while: { $0.path.starts(with: root) }) where row.path != path {
                let said = words(row.text)
                if !said.isEmpty, said != own { groups[member].append((shared(path, row.path), row.text, said)) }
            }
        }
        var holders: [String: Int] = [:]
        for group in groups { for text in Set(group.map(\.key)) { holders[text, default: 0] += 1 } }
        return groups.map { group in
            group.lazy.filter { holders[$0.key] == 1 }.max { $0.depth < $1.depth }?.text
        }
    }
}
