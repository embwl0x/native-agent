import AppKit
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `SystemPermissionSense.swift` | The one table of everything macOS must allow: each grant's name, what it lets the agent do (Info.plist's sentences are these words), its System Settings pane and its symbol, then the order they open in; the first sitting, the later card, Trust and the grants reading all read it |

public enum SystemPermissionCapability: String, CaseIterable, Sendable {
    case speechRecognition
    case microphone
    case accessibility
    case location
    case fullDiskAccess
    case screenRecording
    case inputMonitoring
    case automation
    case calendars
    case reminders
    case contacts
    case notifications
    case bluetooth
    case camera
    case photos

    private var row: (name: String, purpose: String, pane: String?, symbol: String) {
        switch self {
        case .speechRecognition: ("Speech Recognition", "turn what you say into words", "Privacy_SpeechRecognition", "waveform")
        case .microphone: ("Microphone", "hear you when you talk to me", "Privacy_Microphone", "mic")
        case .accessibility: (MacFourVerbsReply.accessibilityGrantName, "click, type and move windows on your Mac when you ask", "Privacy_Accessibility", "hand.point.up.left")
        case .location: ("Location Services", "know where this Mac is when you ask", "Privacy_LocationServices", "location")
        case .fullDiskAccess: ("Full Disk Access", "read your Messages history and other protected files when you ask", "Privacy_AllFiles", "internaldrive")
        case .screenRecording: ("Screen Recording", "see your screen when you ask", "Privacy_ScreenCapture", "display")
        case .inputMonitoring: ("Input Monitoring", "stop my hands when yours start", "Privacy_ListenEvent", "keyboard")
        case .automation: ("Automation", "work in your apps when you ask", "Privacy_Automation", "macwindow")
        case .calendars: ("Calendar", "read your calendar and add events", "Privacy_Calendars", "calendar")
        case .reminders: ("Reminders", "read your reminders and add new ones", "Privacy_Reminders", "checklist")
        case .contacts: ("Contacts", "look up the people you mention", "Privacy_Contacts", "person.crop.circle")
        case .notifications: ("Notifications", "let you know when something needs you", nil, "bell")
        case .bluetooth: ("Bluetooth", "work with a Bluetooth device when you ask", "Privacy_Bluetooth", "dot.radiowaves.left.and.right")
        case .camera: ("Camera", "use the camera when you ask", "Privacy_Camera", "camera")
        case .photos: ("Photos", "find photos in your library when you ask", "Privacy_Photos", "photo.on.rectangle")
        }
    }

    public var displayName: String { row.name }
    public var purpose: String { row.purpose }
    public var settingsAnchor: String? { row.pane }
    public var symbol: String { row.symbol }

    public static let requestable = allCases.filter { $0 != .automation }.map(\.rawValue).joined(separator: ", ")
}

public struct SystemPermissionSense: Sendable, Equatable, Identifiable {
    public let id: String
    public let capability: SystemPermissionCapability
    public let name: String
    public let purpose: String
    public let source: String?

    private init(_ capability: SystemPermissionCapability, source: String? = nil) {
        id = "privacy:" + capability.rawValue
        self.capability = capability
        (name, purpose, self.source) = (capability.displayName, capability.purpose, source)
    }

    private init?(app: String, source: String? = nil) {
        guard let bundle = AppleScriptExecution.automationTargetBundleIDs[app] else { return nil }
        id = "applescript:" + bundle
        capability = .automation
        (name, purpose, self.source) = (app, "work in " + app + " when you ask", source)
    }

    public static let grants: [Self] = [.init(.notifications), .init(.calendars, source: "calendar"), .init(.reminders, source: "reminders"),
        .init(.contacts), .init(.photos), .init(.location), .init(.microphone), .init(.speechRecognition), .init(.camera), .init(.bluetooth),
        .init(.accessibility), .init(.screenRecording), .init(.inputMonitoring), .init(.fullDiskAccess)]

    public static let apps: [Self] = AppleScriptExecution.automationTargetApps.compactMap { app in
        .init(app: app, source: [MacIntegrationID.mail, MacIntegrationID.messages].first { MacIntegrationID.displayName(for: $0) == app })
    }

    private static let table = Dictionary(uniqueKeysWithValues: (grants + apps).map { ($0.id, $0) })

    public static func named(_ id: String) -> Self? { SystemPermissionPreflight.grantTarget(id).flatMap { table[$0] } }

    @concurrent public static func onThisMac() async -> [Self] {
        let installed = apps.filter { sense in
            AppleScriptExecution.automationTarget(sense.id).flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } != nil
        }
        let table = grants + installed
        let order = SystemPermissionPreflight.frictionOrder(table.map(\.id))
        return order.compactMap(Self.named)
    }

    @concurrent public static func off() async -> [Self] {
        let senses = await onThisMac()
        let readings = await SystemPermissionPreflight.cardReadings(senses.map(\.id), mode: nil)
        return readings.compactMap { id, reading in
            [.denied, .notDetermined, .restricted].contains(reading.status) || reading.appClosed
                || reading.needsRestart ? named(id) : nil
        }
    }

    public var needsFullMac: Bool { [.accessibility, .screenRecording, .inputMonitoring].contains(capability) }
}
