import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChromeConversationTab.swift` | Chrome tab inventory and partial updates for the same tab |

struct ChromeConversationTab: Sendable {
    let tabID: Int64
    let groupID: Int64?
    let userSequence: JSONValue
    let title: String?
    let url: String?
    let audible: JSONValue
    let mutedInfo: JSONValue

    static func inventory(_ values: [JSONValue], previous: [Int64: Self]) -> [Int64: Self]? {
        var tabs: [Int64: Self] = [:]
        for value in values {
            guard case .object(let fields) = value, case .int(let id)? = fields["tabId"],
                  fields["userSequence"] != nil,
                  let tab = Self(result: fields, previous: previous[id]), tabs[id] == nil else { return nil }
            tabs[id] = tab
        }
        return tabs
    }

    init?(result: [String: JSONValue], previous: Self? = nil) {
        guard case .int(let id)? = result["tabId"], id >= 0 else { return nil }
        let prior = previous?.tabID == id ? previous : nil
        guard case .int(let sequence)? = result["userSequence"] ?? prior?.userSequence, sequence >= 0 else { return nil }
        tabID = id; userSequence = .int(sequence)
        if case .int(let group)? = result["groupId"] { groupID = group }
        else { groupID = prior?.groupID }
        title = result["title"]?.stringValue ?? prior?.title
        url = result["url"]?.stringValue ?? prior?.url
        audible = result["audible"] ?? prior?.audible ?? .null
        mutedInfo = result["mutedInfo"] ?? prior?.mutedInfo ?? .null
    }
}
