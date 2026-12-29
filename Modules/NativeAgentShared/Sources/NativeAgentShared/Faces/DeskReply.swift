import Foundation
// Blueprint: | `DeskReply.swift` | `DeskReply`: the link a Desk item's Reply carries on the Mac, by the item's handle, and what taking it puts in the user's hand (`InHand`): the question that waits on the user there, by the waiting row's own identity and as it was asked, or the item by its title when it asks nothing and the Desk still offers it |

public struct DeskReply: Equatable, Sendable {
    private static let door = "page:desk/reply:"

    public let handle: String

    public init(handle: String) { self.handle = handle }

    public init?(link: String) {
        guard link.hasPrefix(Self.door), link.count > Self.door.count else { return nil }
        handle = String(link.dropFirst(Self.door.count))
    }

    public var link: String { Self.door + handle }
    private var place: String { "page:desk/" + handle }

    public func question(in waiting: WaitingFace) -> InHand? {
        matter(in: waiting).map { Self.hand(on: $0) }
    }

    public func matter(in waiting: WaitingFace) -> WaitingMatter? {
        waiting.matters.first { $0.kind == .desk && $0.ref == handle }
    }

    public static func hand(on matter: WaitingMatter, row: String? = nil) -> InHand {
        InHand(.item, line: matter.title, message: "", start: .init(block: row ?? matter.rowID), words: matter.asked,
               page: DeskReply(handle: matter.ref).place)
    }

    public func item(on desk: PartFace?) -> InHand? {
        guard let desk, desk.allRows.contains(where: { row in (row.actions ?? []).contains { $0.open == link } }) else { return nil }
        let opened = desk.opened.flatMap { $0.link == place ? $0.title : nil }
        return InHand(.item, line: opened ?? desk.allRows.first { $0.id == handle }?.title ?? "Desk item", message: "", page: place)
    }
}
