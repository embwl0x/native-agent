import Foundation
// Blueprint: | `PaneViewSight.swift` | What a pane's live page shows as the window process holds it, for the agent's pane.read: its view's key, the admitted address it was given, the address it is on now, its title, its visible text (bounded) and why it could not be read |

public struct PaneViewSight: Codable, Sendable, Equatable {
    public static let textLimit = 24 * 1024

    public var key: String
    public var source: String?
    public var url: String?
    public var title: String?
    public var text: String?
    public var failure: String?

    public init(key: String, source: String?, url: String?, title: String?, text: String?, failure: String?) {
        self.key = key; self.source = source; self.url = url; self.title = title; self.text = text; self.failure = failure
    }
}
