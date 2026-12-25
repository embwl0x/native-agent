import Foundation
// Blueprint: | `ZoneRead.swift` | One page of what changed after a place, and the place it reaches; a page that could not be fetched is no page |

public struct ZoneRead: Sendable {
    public var changed: [ZoneThing]
    public var deleted: [String]
    public var place: Data?
    public var more: Bool

    public init(changed: [ZoneThing] = [], deleted: [String] = [], place: Data? = nil, more: Bool = false) {
        self.changed = changed
        self.deleted = deleted
        self.place = place
        self.more = more
    }
}
