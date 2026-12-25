import Foundation
// Blueprint: | `RendererInspectorReport.swift` | Renderer Inspector subscription and observation state |

public struct RendererInspectorReport: Codable, Sendable, Equatable {
    public var connection: UUID
    public var view: UUID?
    public var subscription: UUID?
    public var mounted: Bool
    public var observing: Bool
    public var pending: Bool
    public var issue: String?
    public init(connection: UUID, view: UUID?, subscription: UUID?, mounted: Bool, observing: Bool, issue: String?, pending: Bool = false) {
        self.connection = connection
        self.view = view
        self.subscription = subscription
        self.mounted = mounted
        self.observing = observing
        self.pending = pending
        self.issue = issue
    }
}
