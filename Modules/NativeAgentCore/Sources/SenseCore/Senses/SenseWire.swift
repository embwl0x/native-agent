import Foundation
import PersistenceCore
// Blueprint: | `SenseWire.swift` | Sense wire bounds and request limit validation |

/// Shape and byte bounds checked independently on both sides of the sense plug.
public enum SenseWire {
    public static let newsBytes = 4_000, htmlBytes = 256 * 1_024, stateKeyBytes = 256, stateValueBytes = AbilityStore.notebookValueBytes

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

    public static func validStateKey(_ key: String) -> Bool { !key.isEmpty && key.utf8.count <= stateKeyBytes }
}
