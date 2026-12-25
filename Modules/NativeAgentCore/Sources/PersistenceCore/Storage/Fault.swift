import Foundation
import NativeAgentCore
// Blueprint: | `Fault.swift` | `Fault`, the one form a fault is read in from the thing that has it: its address and plain name, what is wrong in its own words, since when, the remedy an action's no would carry, and who steered it. Nothing files one. Also who has faults, and `Fault.Moved`: an owner whose fault stands in memory alone says it moved |

public struct Fault: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let words: String
    public let since: Date?
    public let remedy: JSONValue
    public let page: String?
    public let ability: String?
    public let steeredBy: [String]?

    public init(id: String, title: String, words: String, since: Date?, remedy: JSONValue, page: String? = nil,
                ability: String? = nil, steeredBy: [String]? = nil) {
        self.id = id
        self.title = title
        self.words = words
        self.since = since
        self.remedy = remedy
        self.page = page
        self.ability = ability
        self.steeredBy = steeredBy
    }

    public enum Owner: String, CaseIterable, Sendable {
        case abilities = "Abilities", contacts = "Contacts", cutOffTurns = "Cut-off turns", doctor = "Doctor", endings = "My last runs", mind = "Mind", turns = "Turns"
    }

    public struct Moved: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
        let owner: Owner

        public static func makeNotification(_ message: Self) -> Notification {
            Notification(name: name, object: nil, userInfo: ["owner": message.owner.rawValue])
        }

        public static func owner(_ notification: Notification) -> Owner? {
            (notification.userInfo?["owner"] as? String).flatMap(Owner.init(rawValue:))
        }
    }

    public static func moved(_ owners: Owner...) {
        for owner in owners { NotificationCenter.default.post(Moved(owner: owner)) }
    }

    public var owner: String? { remedy.objectValue?["owner"]?.stringValue }
    public var tap: String? { remedy.objectValue?["tap"]?.stringValue }
    public var nextCall: JSONValue? { remedy.objectValue?["next_call"].flatMap { $0 == .null ? nil : $0 } }
    public var isForUser: Bool { tap != nil && nextCall == nil }
}
