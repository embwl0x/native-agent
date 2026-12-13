// Blueprint: | `FaceNavigationRequest.swift` | Destination and presentation policy |

public struct FaceNavigationRequest: Codable, Sendable, Equatable {
    public var destination: FaceDestination
    public var policy: FacePresentationPolicy
    public var observeLanding: Bool?
    public init(destination: FaceDestination, policy: FacePresentationPolicy, observeLanding: Bool? = nil) {
        self.destination = destination
        self.policy = policy
        self.observeLanding = observeLanding
    }
}
