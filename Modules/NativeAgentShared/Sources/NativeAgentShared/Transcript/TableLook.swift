import Observation
// Blueprint: | `TableLook.swift` | How the user left one transcript table: seen as itself or as its chart, and the order its rows stand in; `TableLooks`, one look for each table by its block, shared by every window that shows it and kept until the app quits |

@MainActor @Observable public final class TableLook {
    public var choice: ChatTableOrder.Choice?
    public var charted = false

    #if os(iOS)
    public let attention = FaceAttention()

    public func select(_ point: InHand.Point) {
        attention.hold(point.x, point: point, byPerson: false)
    }
    #endif

    public init() {}
}

@MainActor public final class TableLooks {
    private var looks: [String: TableLook] = [:]

    public init() {}

    public subscript(block: String) -> TableLook {
        if let look = looks[block] { return look }
        let look = TableLook()
        looks[block] = look
        return look
    }
}
