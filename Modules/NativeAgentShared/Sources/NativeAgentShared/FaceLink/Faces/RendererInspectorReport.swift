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

    private enum CodingKeys: String, CodingKey {
        case connection, view, subscription, mounted, observing, pending, issue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connection = try container.decode(UUID.self, forKey: .connection)
        view = try container.decodeIfPresent(UUID.self, forKey: .view)
        subscription = try container.decodeIfPresent(UUID.self, forKey: .subscription)
        mounted = try container.decode(Bool.self, forKey: .mounted)
        observing = try container.decode(Bool.self, forKey: .observing)
        pending = try container.decodeIfPresent(Bool.self, forKey: .pending) ?? false
        issue = try container.decodeIfPresent(String.self, forKey: .issue)
    }
}
