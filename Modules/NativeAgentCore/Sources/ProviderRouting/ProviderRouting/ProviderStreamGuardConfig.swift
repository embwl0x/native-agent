import Foundation
// Blueprint: | `ProviderStreamGuardConfig.swift` | Provider recovery and stream limits from the environment |

public struct ProviderStreamGuardConfig: Sendable, Equatable {
    public var idleTimeout: TimeInterval
    public var wallTimeout: TimeInterval
    /// Configured timeouts are finite and capped at one day for safe nanosecond conversion.
    public static let maximumTimeout: TimeInterval = 86_400

    public init(
        idleTimeout: TimeInterval = 90,
        wallTimeout: TimeInterval = 600
    ) {
        self.idleTimeout = idleTimeout
        self.wallTimeout = wallTimeout
    }

    public static func fromEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ProviderStreamGuardConfig {
        let defaults = ProviderStreamGuardConfig()
        return ProviderStreamGuardConfig(
            idleTimeout: seconds(
                from: environment,
                key: "NATIVE_AGENT_PROVIDER_STREAM_IDLE_TIMEOUT_SEC",
                absent: defaults.idleTimeout
            ),
            wallTimeout: seconds(
                from: environment,
                key: "NATIVE_AGENT_PROVIDER_STREAM_WALL_TIMEOUT_SEC",
                absent: defaults.wallTimeout
            )
        )
    }

    private static func seconds(
        from environment: [String: String],
        key: String,
        absent: TimeInterval
    ) -> TimeInterval {
        guard let raw = environment[key] else { return absent }
        // Keep invalid configuration unavailable until validate(), rather than substituting a different deadline in this nonthrowing constructor.
        return TimeInterval(raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .nan
    }

    public func validate() throws {
        for (key, value) in [("NATIVE_AGENT_PROVIDER_STREAM_IDLE_TIMEOUT_SEC", idleTimeout),
                             ("NATIVE_AGENT_PROVIDER_STREAM_WALL_TIMEOUT_SEC", wallTimeout)] {
            guard value.isFinite, (0...Self.maximumTimeout).contains(value) else {
                throw ProviderFailure.Diagnostic(cause: .routingUnavailable,
                    detail: """
                        Invalid \(key): supply finite seconds in 0...86400 (zero disables this deadline). Correct the environment setting and restart \
                        NativeAgent; no request was sent.
                        """)
            }
        }
    }
}
