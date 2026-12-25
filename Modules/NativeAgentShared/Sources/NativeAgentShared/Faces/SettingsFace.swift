import Foundation
// Blueprint: | `SettingsFace.swift` | Finished settings groups, preference scalars and permission-guide steps at the settings feed key |

public struct SettingsFace: FaceValue {
    public struct Window: FaceValue {
        public let leaves: Set<String>
        public let replacements: [String: UUID]
        public let issue: String?
        public let settledThrough: UUID?
        public let connection: UUID
        public init(leaves: Set<String> = [], replacements: [String: UUID] = [:], settledThrough: UUID? = nil, issue: String? = nil, connection: UUID) {
            self.leaves = leaves
            self.replacements = replacements
            self.settledThrough = settledThrough
            self.issue = issue
            self.connection = connection
        }
    }
    public var window: Window?
    public var providers = ProviderSettingsFace()
    public var trust = TrustSettingsFace()
    public var persona = PersonaSettingsFace()
    public var connectors = ConnectorSettingsFace()
    public var permissions = PermissionSettingsFace()
    public var updates: SoftwareUpdateSettingsFace?
    public var preferences: [String: PartFace.Value] = [:]
    public var preferenceIssues: [String: String] = [:]
    public var hasReadPreferences = false

    public init() {}
}

public struct SoftwareUpdateSettingsFace: FaceValue {
    public static let checkTitle = "Check for updates…"

    public enum Unavailability: FaceValue {
        case feedNotPublished, notConfigured
        public var message: String { "I can’t check for updates in this copy." }
        public var detail: String { "To update, download the latest release and drag it to Applications." }
    }
    public struct Source: FaceValue {
        public let availableVersion: String?
        public init(availableVersion: String?) {
            self.availableVersion = availableVersion
        }
    }
    public let source: Source
    public init(source: Source) {
        self.source = source
    }
}

public struct TrustSettingsFace: FaceValue {
    public var policy: TrustPolicy?
    public var effectiveMacControlPolicy: MacControlPolicyWireSnapshot?
    public var issue: String?
    public var word = "Reading Trust…"
    public var activePreset: String?
    public var fullMacGrantIsActive: Bool?
    public var hasPolicy: Bool { policy != nil }
    public init() {}
}

public struct PersonaSettingsFace: FaceValue {
    public var profile: PersonalityProfile?
    public var documents: [PersonaDocSpec] = []
    public var profileIssue: String?
    public var documentsIssue: String?
    public var displayName = ""
    public init() {}
}

public struct ConnectorSettingsFace: FaceValue {
    public struct Slack: FaceValue {
        public let allowedChannelIds: Set<String>
        public let allowedUserIds: Set<String>
        public let requireMention: Bool
        public init(allowedChannelIds: Set<String>, allowedUserIds: Set<String>, requireMention: Bool) {
            self.allowedChannelIds = allowedChannelIds
            self.allowedUserIds = allowedUserIds
            self.requireMention = requireMention
        }
    }
    public var slack: Slack?
    public var slackIssue: String?
    public init() {}
}

public struct PermissionSettingsFace: FaceValue {
    public struct Dock: FaceValue {
        public enum Step: String, Codable, Sendable { case drag, turnOn, allowed, notice }
        public let step: Step
        public let line: String
        public let highlight: String?
        public init(step: Step, line: String, highlight: String? = nil) { self.step = step; self.line = line; self.highlight = highlight }
    }
    public var docks: [String: Dock] = [:]
    public init() {}
}
