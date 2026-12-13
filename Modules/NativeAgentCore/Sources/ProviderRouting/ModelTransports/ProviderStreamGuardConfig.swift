import Foundation
// Blueprint: | `ProviderStreamGuardConfig.swift` | Validates provider timeout settings from the environment for dream preview and delegation |

public struct ProviderStreamGuardConfig: Sendable, Equatable {
    public var idleTimeout: TimeInterval?
    public var wallTimeout: TimeInterval?
    public static let maximumTimeout: TimeInterval = 86_400

    public init(
        idleTimeout: TimeInterval? = nil,
        wallTimeout: TimeInterval? = nil
    ) {
        self.idleTimeout = idleTimeout
        self.wallTimeout = wallTimeout
    }

    public static func fromEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ProviderStreamGuardConfig {
        ProviderStreamGuardConfig(
            idleTimeout: seconds(
                from: environment,
                key: "NATIVE_AGENT_PROVIDER_STREAM_IDLE_TIMEOUT_SEC"
            ),
            wallTimeout: seconds(
                from: environment,
                key: "NATIVE_AGENT_PROVIDER_STREAM_WALL_TIMEOUT_SEC"
            )
        )
    }

    private static func seconds(
        from environment: [String: String],
        key: String
    ) -> TimeInterval? {
        guard let raw = environment[key] else { return nil }
        return TimeInterval(raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .nan
    }

    public func validate() throws {
        for (key, value) in [("NATIVE_AGENT_PROVIDER_STREAM_IDLE_TIMEOUT_SEC", idleTimeout),
                             ("NATIVE_AGENT_PROVIDER_STREAM_WALL_TIMEOUT_SEC", wallTimeout)] {
            guard let value else { continue }
            guard value.isFinite, (0...Self.maximumTimeout).contains(value) else {
                throw ProviderFailure.Diagnostic(cause: .routingUnavailable,
                    detail: """
                        Invalid \(key): supply finite seconds in 0...86400. Correct the environment setting and restart \
                        NativeAgent; no request was sent.
                        """)
            }
        }
    }
}
