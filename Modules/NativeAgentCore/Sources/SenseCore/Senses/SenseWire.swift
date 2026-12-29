import Foundation
import PersistenceCore
// Blueprint: | `SenseWire.swift` | Sandbox callback names, payloads, replies and sense output validation |

public enum SenseWire {
    public static let newsBytes = 4_000, htmlBytes = 256 * 1_024
    public static let progress = "progress", log = "log", logBytes = 2_048
    public static let callbackBytes = 2 * 1_024 * 1_024

    public enum Reply: String, Sendable {
        case source = "source_reply", state = "state_reply", app = "app_reply", act = "act_reply"
        case publish = "publish_reply", present = "present_reply", notify = "notify_reply"

        public var carriesJSON: Bool {
            switch self {
            case .source, .state, .app, .act: true
            case .publish, .present, .notify: false
            }
        }
    }

    public enum Callback: String, Sendable {
        case sourceRead = "source_read", sourceWatch = "source_watch", sourceCopy = "source_copy"
        case get = "state_get", set = "state_set", delete = "state_delete", list = "state_list", cas = "state_cas"
        case appRead = "app_read", act, publish, present, notify

        public var reply: Reply {
            switch self {
            case .sourceRead, .sourceWatch, .sourceCopy: .source
            case .get, .set, .delete, .list, .cas: .state
            case .appRead: .app
            case .act: .act
            case .publish: .publish
            case .present: .present
            case .notify: .notify
            }
        }

        public var needsPayload: Bool { reply != .source }
    }

    public static func decodePage(_ input: [String: JSONValue], corner: SenseCorner) throws -> NativePage {
        var fields = input
        fields["corner"] = try JSONValue.fromEncodable(corner)
        for key in ["things", "folded"] where fields[key] == nil || fields[key] == .null { fields[key] = .array([]) }
        if case .array(let things)? = fields["things"] {
            fields["things"] = .array(things.map { thing in
                guard case .object(var row) = thing else { return thing }
                if row["verbs"] == nil || row["verbs"] == .null { row["verbs"] = .array([]) }
                return .object(row)
            })
        }
        return try JSONDecoder().decode(NativePage.self, from: JSONValue.object(fields).serializedData(pretty: false))
    }

    public static func validatePage(_ page: NativePage,
                                    textError: String = "Sense page exceeds the text ceiling; fold it and offer more.") throws(SenseFailure) {
        guard !page.address.isEmpty else { throw SenseFailure(code: "bad_output", message: "Sense page requires an address and at most 40,000 text bytes.") }
        guard page.text.utf8.count <= NativePage.maximumTextBytes else { throw SenseFailure(code: "bad_output", message: textError) }
    }

    public static func news(_ value: JSONValue?, senseID: String, version: Int,
                            error: String = "Sense news requires an address and summary.") throws(SenseFailure) -> SenseNews {
        guard case .object(let fields)? = value, case .string(let address)? = fields["address"],
              case .string(let summary)? = fields["summary"], summary.utf8.count <= newsBytes else {
            throw SenseFailure(code: "bad_output", message: error)
        }
        return SenseNews(senseID: senseID, version: version, address: address, summary: summary, at: Date())
    }

    public static func view(_ value: JSONValue?, senseID: String, version: Int) throws(SenseFailure) -> SenseInteractiveView? {
        if value == .null { return nil }
        guard case .object(let fields)? = value, case .string(let title)? = fields["title"],
              case .string(let html)? = fields["html"], html.utf8.count <= htmlBytes else {
            throw SenseFailure(code: "bad_output", message: "Sense view requires title and at most 256 KiB of HTML.")
        }
        return SenseInteractiveView(senseID: senseID, version: version, title: title, html: html)
    }
}
