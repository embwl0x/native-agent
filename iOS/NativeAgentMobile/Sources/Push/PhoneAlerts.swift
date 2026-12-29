import Foundation
import NativeAgentShared
import Observation
import UserNotifications
// Blueprint: | `PhoneAlerts.swift` | The three dated facts an alert needs on this iPhone: this iPhone's permission and iCloud's two registrations, each missing one named with its remedy |

@MainActor @Observable
final class PhoneAlerts {
    static let shared = PhoneAlerts()

    private(set) var registrations: [DevicePushRegistration: DevicePushReading] = [:]
    private(set) var permission: (isOn: Bool, at: Date)?

    private init() {}

    var failed: [DevicePushRegistration] { DevicePushRegistration.allCases.filter { registrations[$0]?.failure != nil } }

    func note(_ readings: [DevicePushRegistration: DevicePushReading]) {
        registrations.merge(readings) { _, new in new }
        for (kind, reading) in readings {
            guard let failure = reading.failure else { continue }
            _ = PhoneNoticeCauses.shared.noted("iCloud didn\u{2019}t set up \(kind.rawValue) on this \(PhoneDevice.name).", cause: failure)
        }
    }

    func readPermission() async {
        permission = (await Self.showsAlerts(), Date())
    }

    private nonisolated static func showsAlerts() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let allowed = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
                let shown = [settings.alertSetting, settings.lockScreenSetting, settings.notificationCenterSetting].contains(.enabled)
                continuation.resume(returning: allowed && shown)
            }
        }
    }

    var section: PartFace.Section {
        PartFace.Section(id: "alerts", title: "Alerts",
            footer: "Ready means an alert can reach this \(PhoneDevice.name). It doesn\u{2019}t say one was shown or seen, and Focus can hold one back.",
            rows: [permissionRow] + DevicePushRegistration.allCases.map(row))
    }

    private var permissionRow: PartFace.Row {
        guard let permission else { return .init(id: "permission", title: "Alerts on this \(PhoneDevice.name)", value: "Not checked yet") }
        guard !permission.isOn else {
            return .init(id: "permission", title: "Alerts on this \(PhoneDevice.name)", detail: Self.checked(permission.at), value: "On")
        }
        return .init(id: "permission", title: "Alerts on this \(PhoneDevice.name)",
                     detail: "Requests still reach your Inbox. \(Self.checked(permission.at))",
                     value: "Off", tone: .attention, actions: [.init(id: "settings", label: "Open Settings", call: .init("phone.alerts.settings"))])
    }

    private func row(_ kind: DevicePushRegistration) -> PartFace.Row {
        let title: String
        let missing: String
        switch kind {
        case .messages: title = "New messages"; missing = "They arrive when you open NativeAgent."
        case .alerts: title = "Alerts from your Mac"; missing = "Requests still reach your Inbox when you open NativeAgent."
        }
        guard let reading = registrations[kind] else { return .init(id: kind.rawValue, title: title, value: "Not checked yet") }
        guard reading.failure != nil else {
            return .init(id: kind.rawValue, title: title, detail: Self.checked(reading.at), value: "Ready")
        }
        return .init(id: kind.rawValue, title: title, detail: """
            iCloud didn\u{2019}t set this up. \(missing) Leave NativeAgent and open it again to retry. \(Self.checked(reading.at))
            """, value: "Not ready", tone: .attention)
    }

    private static func checked(_ date: Date) -> String {
        "Checked \(date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened))."
    }
}
