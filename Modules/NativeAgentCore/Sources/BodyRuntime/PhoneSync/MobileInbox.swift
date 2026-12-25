import DeskCore
import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `MobileInbox.swift` | Inbox rows projected into the phone snapshot format. |

enum MobileInbox {
    static let maximumRows = 300
    static let maximumActiveRows = 200
    static let maximumEncodedBytes = 384 * 1024

    static func data(
        from items: [InboxItemRecord],
        encoder: JSONEncoder
    ) throws -> (data: Data, included: Int) {
        var active: [InboxItemRecord] = []
        var resolved: [InboxItemRecord] = []
        active.reserveCapacity(min(maximumActiveRows, items.count))
        resolved.reserveCapacity(min(maximumRows, items.count))
        for item in items {
            if active.count == maximumActiveRows && active.count + resolved.count >= maximumRows { break }
            if item.isActivityPending {
                if active.count < maximumActiveRows { active.append(item) }
            } else if active.count + resolved.count < maximumRows {
                resolved.append(item)
            }
        }
        active.append(contentsOf: resolved.prefix(maximumRows - active.count))
        return try EncodedPrefix.largestPrefix(
            count: active.count, maximumEncodedBytes: maximumEncodedBytes
        ) { try encoder.encode(Array(active.prefix($0))) }
    }
}
