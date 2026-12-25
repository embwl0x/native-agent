// Blueprint: | `LineKey.swift` | `LineKey`: what a line of a table or a timeline is known by, its own name and which of those with that name it is, so it keeps its place in the eye when others come or go around it |

struct LineKey: Hashable {
    let name: String
    let nth: Int

    static func keys(_ names: [String]) -> [LineKey] {
        var seen: [String: Int] = [:]
        return names.map { name in
            let nth = seen[name, default: 0]
            seen[name] = nth + 1
            return LineKey(name: name, nth: nth)
        }
    }
}
