import Foundation
import CoreFoundation
// Blueprint: | `BotRunLimits.swift` | Canonical run and model budget limits. |

public enum BotRunLimits {
    /// User-owned app preference; no bot tool exposes a setter.
    public static let minimumIntervalMinutesKey = "standingBots.minimumIntervalMinutes"
    /// Display-only availability. Admission and scheduling use the checked read.
    public static var minimumInterval: TimeInterval? { try? checkedMinimumInterval() }
    public static func checkedMinimumInterval(in defaults: UserDefaults = .standard) throws -> TimeInterval {
        guard let saved = defaults.object(forKey: minimumIntervalMinutesKey) else { return 15 * 60 }
        guard let value = saved as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite, (1...15).contains(value.doubleValue) else {
            throw StandingBotsError.invalidValue("""
                Closest a bot may run is unreadable. Set it to a number from 1 to 15 minutes in Helpers settings before scheduling or \
                changing a cadence.
                """)
        }
        return value.doubleValue * 60
    }
    public static let maximumTokens = 32_000
}
