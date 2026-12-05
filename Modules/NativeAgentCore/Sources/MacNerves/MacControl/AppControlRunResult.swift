import PersistenceCore
// Blueprint: | `AppControlRunResult.swift` | Mac application effect and corroborating observations |

public struct AppControlRunResult: Sendable, Equatable {
    public let requestedName: String
    public let matchedName: String?
    public let bundleIdentifier: String?
    public let processIdentifier: Int32?
    public let launched: Bool
    public let activated: Bool
    public let terminated: Bool
    var observations: [String: JSONValue] = [:]
    public let alreadyInDesiredState: Bool

    public init(
        requestedName: String,
        matchedName: String?,
        bundleIdentifier: String?,
        processIdentifier: Int32?,
        launched: Bool,
        activated: Bool,
        terminated: Bool,
        alreadyInDesiredState: Bool = false
    ) {
        self.requestedName = requestedName
        self.matchedName = matchedName
        self.bundleIdentifier = bundleIdentifier
        self.processIdentifier = processIdentifier
        self.launched = launched
        self.activated = activated
        self.terminated = terminated
        self.alreadyInDesiredState = alreadyInDesiredState
    }
}
