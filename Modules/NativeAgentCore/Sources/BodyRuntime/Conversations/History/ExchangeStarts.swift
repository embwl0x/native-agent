// Blueprint: | `ExchangeStarts.swift` | `ExchangeStarts`: the rows where a whole exchange begins, a run's rows held together, read one row at a time so a longer reading continues a shorter one |

struct ExchangeStarts: Sendable {
    typealias Shape = (role: String, isTool: Bool, run: String?)

    private(set) var rows: [Int] = []
    private var count = 0
    private var opened: [String?: [String: Int]] = [:]

    mutating func admit(_ row: Shape, in room: String?) {
        let index = count
        count += 1
        var continues = false
        if let run = row.run, !run.isEmpty {
            if let first = opened[room]?[run] {
                continues = true
                while let last = rows.last, last > first { rows.removeLast() }
            } else { opened[room, default: [:]][run] = index }
        }
        if index > 0, !continues, row.role == "user", !row.isTool { rows.append(index) }
    }
}
