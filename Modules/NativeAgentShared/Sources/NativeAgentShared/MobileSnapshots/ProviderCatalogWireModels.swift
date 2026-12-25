import Foundation

// Blueprint: | `ProviderCatalogWireModels.swift` | Shared provider/model values and group vocabulary; callers own reasoning policy |

public struct ReasoningEffortOption: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var description: String?
    public init(id: String, label: String, description: String? = nil) {
        self.id = id
        self.label = label
        self.description = description
    }
}

public var defaultReasoningEffortOptions: [ReasoningEffortOption] {
    [
        ReasoningEffortOption(id: "none", label: "None", description: nil),
        ReasoningEffortOption(id: "minimal", label: "Minimal", description: nil),
        ReasoningEffortOption(id: "low", label: "Low", description: nil),
        ReasoningEffortOption(id: "medium", label: "Medium", description: nil),
        ReasoningEffortOption(id: "high", label: "High", description: nil),
        ReasoningEffortOption(id: "xhigh", label: "XHigh", description: nil),
        ReasoningEffortOption(id: "max", label: "Max", description: nil),
        ReasoningEffortOption(id: "ultra", label: "Ultra", description: nil),
        ReasoningEffortOption(id: "default", label: "Default", description: "Use the provider's default reasoning control.")
    ]
}

public struct ProviderModelInfo: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var context_length: Int
    public var supports_streaming: Bool
    public var supports_vision: Bool
    public var supports_tools: Bool
    public var supports_json_mode: Bool
    public var cost_per_1k_in: Double?
    public var cost_per_1k_out: Double?
    public var default_reasoning_effort: String? = nil
    public var supported_reasoning_efforts: [String]? = nil
    public var supports_fast: Bool? = nil
    public var controls_note: String? = nil
    public var offered: Bool? = nil
    public var offer_note: String? = nil

    public var isOffered: Bool { offered != false }

    public init(
        id: String,
        name: String,
        context_length: Int,
        supports_streaming: Bool,
        supports_vision: Bool,
        supports_tools: Bool,
        supports_json_mode: Bool,
        cost_per_1k_in: Double? = nil,
        cost_per_1k_out: Double? = nil,
        default_reasoning_effort: String? = nil,
        supported_reasoning_efforts: [String]? = nil,
        supports_fast: Bool? = nil,
        controls_note: String? = nil,
        offered: Bool? = nil,
        offer_note: String? = nil
    ) {
        self.id = id
        self.name = name
        self.context_length = context_length
        self.supports_streaming = supports_streaming
        self.supports_vision = supports_vision
        self.supports_tools = supports_tools
        self.supports_json_mode = supports_json_mode
        self.cost_per_1k_in = cost_per_1k_in
        self.cost_per_1k_out = cost_per_1k_out
        self.default_reasoning_effort = default_reasoning_effort
        self.supported_reasoning_efforts = supported_reasoning_efforts
        self.supports_fast = supports_fast
        self.controls_note = controls_note
        self.offered = offered
        self.offer_note = offer_note
    }
}

public struct ProviderInfo: Codable, Hashable, Identifiable, Sendable {
    public var id: String { provider_id }
    public var provider_id: String
    public var display_name: String
    public var auth_modes: [String]
    public var auth_status: ProviderAuthStatus
    public var models: [ProviderModelInfo]
    public var auth_mode: String?
    public var default_model: String?
    public var models_note: String? = nil
    public var models_fetched: String? = nil
    public var connectionRevision: String? = nil
    public init(
        provider_id: String,
        display_name: String,
        auth_modes: [String],
        auth_status: ProviderAuthStatus,
        models: [ProviderModelInfo],
        auth_mode: String? = nil,
        default_model: String? = nil,
        models_note: String? = nil,
        models_fetched: String? = nil,
        connectionRevision: String? = nil
    ) {
        self.provider_id = provider_id
        self.display_name = display_name
        self.auth_modes = auth_modes
        self.auth_status = auth_status
        self.models = models
        self.auth_mode = auth_mode
        self.default_model = default_model
        self.models_note = models_note
        self.models_fetched = models_fetched
        self.connectionRevision = connectionRevision
    }

    public var offeredModels: [ProviderModelInfo] { models.filter(\.isOffered) }
}

public enum ModelSlot {
    public static func mayHold(_ model: String, rowOffered: Bool?, savedInSlot: String?) -> Bool {
        guard let rowOffered else { return false }
        return rowOffered || (!model.isEmpty && model == savedInSlot)
    }

    public static func mayHold(_ model: String, row: ProviderModelInfo?, savedInSlot: String?) -> Bool {
        mayHold(model, rowOffered: row?.isOffered, savedInSlot: savedInSlot)
    }

    public static func refusal(note: String?, accountName: String) -> String {
        "No models to choose yet: " + (note ?? "\(accountName) has not listed its models. Refresh to try again.")
    }
}

public struct ProviderTestResult: Codable, Hashable, Sendable {
    public enum Verdict: String, Hashable, Sendable {
        case unsupported, missingCredential, failed, passed, unrecognized

        public var tested: Bool { self == .failed || self == .passed }

        fileprivate var wireStatus: String {
            switch self {
            case .unsupported: "unknown"
            case .missingCredential, .failed: "error"
            case .passed: "ok"
            case .unrecognized: "unrecognized"
            }
        }

        fileprivate init(status: String, tested: Bool) {
            self = switch (status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), tested) {
            case ("unknown", false): .unsupported
            case ("error", false): .missingCredential
            case ("error", true): .failed
            case ("ok", true): .passed
            default: .unrecognized
            }
        }
    }

    public var provider_id: String
    public let verdict: Verdict
    public var response: String?
    public var model_used: String?
    public var detail: String?
    public var error: String?
    public var cause: String? = nil
    public var credential: String? = nil

    private enum CodingKeys: String, CodingKey {
        case provider_id, status, tested, response, model_used, detail, error, cause, credential
    }

    public init(
        provider_id: String,
        verdict: Verdict,
        response: String? = nil,
        model_used: String? = nil,
        detail: String? = nil,
        error: String? = nil,
        cause: String? = nil,
        credential: String? = nil
    ) {
        self.provider_id = provider_id
        self.verdict = verdict
        self.response = response
        self.model_used = model_used
        self.detail = detail
        self.error = error
        self.cause = cause
        self.credential = credential
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        provider_id = try fields.decode(String.self, forKey: .provider_id)
        verdict = try Verdict(status: fields.decode(String.self, forKey: .status), tested: fields.decode(Bool.self, forKey: .tested))
        response = try fields.decodeIfPresent(String.self, forKey: .response)
        model_used = try fields.decodeIfPresent(String.self, forKey: .model_used)
        detail = try fields.decodeIfPresent(String.self, forKey: .detail)
        error = try fields.decodeIfPresent(String.self, forKey: .error)
        cause = try fields.decodeIfPresent(String.self, forKey: .cause)
        credential = try fields.decodeIfPresent(String.self, forKey: .credential)
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(provider_id, forKey: .provider_id)
        try fields.encode(verdict.wireStatus, forKey: .status)
        try fields.encode(verdict.tested, forKey: .tested)
        try fields.encodeIfPresent(response, forKey: .response)
        try fields.encodeIfPresent(model_used, forKey: .model_used)
        try fields.encodeIfPresent(detail, forKey: .detail)
        try fields.encodeIfPresent(error, forKey: .error)
        try fields.encodeIfPresent(cause, forKey: .cause)
        try fields.encodeIfPresent(credential, forKey: .credential)
    }
}

public struct ProviderSurfaceMember: Sendable, Equatable {
    public let surface: String
    public let label: String

    public init(_ surface: String, _ label: String) {
        self.surface = surface
        self.label = label
    }
}

public struct ProviderSurfaceGroup: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let members: [ProviderSurfaceMember]

    public init(id: String, title: String, members: [ProviderSurfaceMember]) {
        self.id = id
        self.title = title
        self.members = members
    }

    public var surfaces: [String] { members.map(\.surface) }

    public var caption: String {
        let names = members.map(\.label)
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }
}

public enum ProviderSurfaceGroups {
    public static let chat = ProviderSurfaceGroup(
        id: "chat", title: "Chat",
        members: [
            .init("chat", "Chat"),
            .init("ios", "iPhone"),
            .init("telegram", "Telegram"),
            .init("slack", "Slack"),
        ]
    )
    public static let work = ProviderSurfaceGroup(
        id: "work", title: "Work",
        members: [
            .init("desk", "Desk"),
            .init("workshop", "Task execution"),
            .init("autonomy", "Independent tasks"),
            .init("training", "Skill practice"),
            .init("diagnostics", "Diagnostics"),
        ]
    )
    public static let mind = ProviderSurfaceGroup(
        id: "memory_and_mind", title: "Memory and mind",
        members: [
            .init("memory", "Memory"),
            .init("dream", "Dreams"),
            .init("rem", "REM"),
            .init("cognition_reflection", "Reflection"),
            .init("self_improvement", "Learning"),
        ]
    )
    public static let hourSurface = "studio_wander"
    public static let hour = ProviderSurfaceGroup(id: "wander_hour", title: "My hour", members: [.init(hourSurface, "My hour")])
    public static let all: [ProviderSurfaceGroup] = [chat, work, mind]
    public static let routing = all + [hour]

    public static let labels: [String: String] = Dictionary(
        uniqueKeysWithValues: routing.flatMap(\.members).map { ($0.surface, $0.label) }
    )

}

public enum ProviderSurfaceLabel: Equatable, Sendable {
    case named(String)
    case unrecognized(String)
    case malformed

    public static func presentation(for rawSurface: String) -> Self {
        let trimmed = rawSurface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == rawSurface, rawSurface == rawSurface.lowercased() else {
            return .malformed
        }
        guard let label = ProviderSurfaceGroups.labels[rawSurface] else {
            return .unrecognized(rawSurface)
        }
        return .named(label)
    }
}
