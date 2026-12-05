import Foundation
import PersistenceCore
// Blueprint: | `NativePage.swift` | Native sense page and its bounded things |

public struct NativeThing: Codable, Sendable, Hashable {
    public var name: String
    public var kind: String
    /// Addresses must remain stable so things can be revisited.
    public var address: String
    public var detail: String?
    public var verbs: [String]

    public init(name: String, kind: String, address: String, detail: String? = nil, verbs: [String] = []) {
        self.name = name; self.kind = kind; self.address = address; self.detail = detail; self.verbs = verbs
    }
}

public struct NativePage: Codable, Sendable, Hashable {
    public var corner: SenseCorner
    public var address: String
    public var title: String
    public var text: String
    public var things: [NativeThing]
    public var folded: [String]
    public var more: String?

    public init(corner: SenseCorner, address: String, title: String, text: String,
                things: [NativeThing] = [], folded: [String] = [], more: String? = nil) {
        self.corner = corner; self.address = address; self.title = title; self.text = text
        self.things = things; self.folded = folded; self.more = more
    }

    public static let maximumTextBytes = 40_000
}
