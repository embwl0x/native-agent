import Foundation
// Blueprint: | `EmbeddingRuntimeSnapshot.swift` | Serving embedding backend, availability and generation snapshot |

public struct EmbeddingRuntimeSnapshot: Sendable, Equatable {
    public var requestedBackend: String
    public var effectiveBackend: String
    public var mode: String
    public var modelId: String
    public var dimensions: Int
    /// Carry serving vector identity on the same snapshot so turn preparation cannot bind query vectors to reread configuration.
    public var embeddingEpoch: String?
    public var coreMLResourcesAvailable: Bool
    public var coreMLLoaded: Bool
    public var modelLoadable: Bool
    public var lastLoadedAt: String?
    public var lastLoadError: String?
    public var loadCount: Int
    public var unloadCount: Int
}
