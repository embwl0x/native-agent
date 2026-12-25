import Foundation
// Blueprint: | `UserLocale.swift` | The user's preferred language with the device's region and clock |

public enum UserLocale {
    public static var current: Locale {
        let current = Locale.autoupdatingCurrent
        var parts = Locale.Components(locale: current)
        parts.languageComponents = Locale.Language.Components(identifier: Locale.preferredLanguages.first ?? current.identifier)
        parts.languageComponents.region = current.region
        parts.hourCycle = current.hourCycle
        return Locale(components: parts)
    }

    public static func clock(hour: Int, minute: Int = 0, locale: Locale) -> String {
        let instant = Date(timeIntervalSinceReferenceDate: Double(hour) * 3600 + Double(minute) * 60)
        return words(instant, Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: .gmt))
    }

    public static func words(_ date: Date, _ style: Date.FormatStyle) -> String {
        date.formatted(style).replacingOccurrences(of: "\u{202F}", with: " ")
    }
}
