import Foundation
import NativeAgentShared
// Blueprint: | `InboxItemRecord.swift` | Phone Inbox row projection from the shared wire record |


extension InboxItemRecord {
    var isUnread: Bool { status == "unread" }
}
