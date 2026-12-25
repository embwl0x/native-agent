import Foundation
// Blueprint: | `ProviderRequestLifetime.swift` | What one provider request tells its caller: the model is asked, sent, answered, and every sign of life between |

public struct ProviderRequestLifetime: Sendable {
    public var activity: (@Sendable () -> Void)?
    public var admitted: (@Sendable () -> Void)?
    public var asking: (@Sendable () async -> Void)?
    public var sending: (@Sendable () -> Void)?
    package var transportDispatched: (@Sendable () -> Void)?
    public var dispatched: (@Sendable () -> Void)?
    public var status: (@Sendable (_ kind: String, _ text: String) async -> Void)?
    public var response: (@Sendable (URLResponse) -> Void)?
    public init() {}
}
