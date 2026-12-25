import NativeAgentCore
import NativeAgentShared
// Blueprint: | `Reach.swift` | How far one list read goes: a page for a mind, all that was asked for a running program |

public enum Reach: TurnPart, Sendable {
    case mind
    case code(room: Int)

    public static let unset = Reach.mind
    package static let held = 8 * 1024 * 1024
    package static let script = held - 256 * 1024
    package static let recorded = 256 * 1024

    package var isCode: Bool { if case .code = self { true } else { false } }

    package func rows(_ asked: Int?, usual: Int, most: Int) -> Int {
        switch self {
        case .mind: max(1, min(asked ?? usual, most))
        case .code: max(1, min(asked ?? .max, Int(Int32.max)))
        }
    }

    package func ranked(_ asked: Int?, usual: Int, most: Int) -> Int { rows(asked ?? usual, usual: usual, most: most) }

    package var room: Int {
        switch self {
        case .mind: .max
        case .code(let room): room
        }
    }

    package func bytes(_ page: Int) -> Int { isCode ? max(page, room) : page }

    package func taking<Row>(_ rows: some Sequence<Row>, spent: inout Int, written: (Row) throws -> JSONValue) rethrows -> [JSONValue] {
        guard isCode else { return try rows.map(written) }
        var taken: [JSONValue] = []
        for row in rows {
            let value = try written(row)
            let bytes = ((try? value.serializedData(pretty: false).count) ?? 0) + 1
            guard spent + bytes <= room || spent == 0 else { break }
            spent += bytes
            taken.append(value)
        }
        return taken
    }

    package func told<Row, Told: DoorAnswer>(_ rows: some Sequence<Row>, spent: inout Int, _ tell: (Row) throws -> Told) throws -> [Told] {
        guard isCode else { return try rows.map(tell) }
        var told: [Told] = []
        let taken = try taking(rows, spent: &spent) { row in
            let one = try tell(row)
            told.append(one)
            return .object(try one.fields())
        }
        return Array(told.prefix(taken.count))
    }
}

extension Turn {
    package var reach: Reach {
        get { self[Reach.self] }
        set { self[Reach.self] = newValue }
    }
}
