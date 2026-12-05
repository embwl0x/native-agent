import Foundation
// Blueprint: | `ProviderRequestLifetime.swift` | Provider request activity receipts |

public struct ProviderRequestLifetime: Sendable {
    public var activity: (@Sendable () -> Void)?
    public var admitted: (@Sendable () -> Void)?
    public var sending: (@Sendable () -> Void)?
    public var dispatched: (@Sendable () -> Void)?
    public var status: (@Sendable (_ kind: String, _ text: String) async -> Void)?
    /// Headers supply server pacing before body decoding can fail.
    public var response: (@Sendable (URLResponse) -> Void)?
    public init() {}
}
