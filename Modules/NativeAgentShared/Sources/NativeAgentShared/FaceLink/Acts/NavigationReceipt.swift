// Blueprint: | `NavigationReceipt.swift` | Navigation disposition and failure |

public struct NavigationReceipt: Codable, Sendable, Equatable {
    public var disposition: FaceNavigationDisposition
    public var destination: FaceDestination?
    public var reason: String?
    public var landed: SceneReport?
    public init(disposition: FaceNavigationDisposition, destination: FaceDestination?, reason: String?, landed: SceneReport? = nil) {
        self.disposition = disposition
        self.destination = destination
        self.reason = reason
        self.landed = landed
    }
}
