import Foundation
// Blueprint: | `ProviderRoutingFaceValues.swift` | Checked routing and preference values shared by execution and faces |

public struct SurfacePreference: Sendable, Codable, Equatable {
    public var surface: String
    public var model: String
    public var reasoningEffort: String
    public var serviceTier: String

    public init(
        surface: String,
        model: String,
        reasoningEffort: String,
        serviceTier: String = "default"
    ) {
        self.surface = surface
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.serviceTier = serviceTier
    }
}

public struct ProviderRoutingSnapshot: Sendable, Codable, Equatable {
    public let revision: Double
    public let preferences: [String: SurfacePreference]
    public let activeProviders: [String: String]
    public let pinnedProviders: [String: String]?
    public let pinnedModels: [String: String]
    public let telegramPinDiffers: Bool?
    public var modelOverrideSurfaces: Set<String> {
        Set(pinnedModels.keys).union(preferences.keys.filter { surface in
            surface != "chat" && (preferences[surface]?.model != preferences["chat"]?.model
                || (activeProviders[surface] ?? activeProviders["chat"]) != activeProviders["chat"])
        })
    }
    public let unusablePicks: [String: String]
    public enum CatalogIssue: Sendable, Equatable { case unverified, missing }
    public var catalogIssues: [String: CatalogIssue] = [:]

    private enum CodingKeys: CodingKey {
        case revision, preferences, activeProviders, pinnedProviders, pinnedModels, telegramPinDiffers, unusablePicks
    }

    public init(
        preferences: [String: SurfacePreference],
        activeProviders: [String: String],
        pinnedModels: [String: String],
        pinnedProviders: [String: String]? = nil,
        telegramPinDiffers: Bool? = nil,
        unusablePicks: [String: String] = [:],
        revision: Double = 0
    ) {
        self.revision = revision
        self.preferences = preferences
        self.activeProviders = activeProviders
        self.pinnedProviders = pinnedProviders
        self.pinnedModels = pinnedModels
        self.telegramPinDiffers = telegramPinDiffers
        self.unusablePicks = unusablePicks
    }
}

public struct ProviderSurfaceRowSet: Sendable, Codable, Equatable {
    public let visibleSurfaces: [String]
    public let unsupportedStoredKeys: [String]
    public init(visibleSurfaces: [String], unsupportedStoredKeys: [String]) {
        self.visibleSurfaces = visibleSurfaces
        self.unsupportedStoredKeys = unsupportedStoredKeys
    }
}
