import Foundation
import PersistenceCore
// Blueprint: | `ContextSourceDescriptor.swift` | Context source descriptors and entity contracts |

public struct ContextEntity: Codable, Equatable, Hashable, Sendable {
    public static let actKind = "act"
    public static let exchangeKind = "lived_exchange"
    public let kind: String
    public let id: String
    public let label: String

    public init(kind: String, id: String, label: String) {
        self.kind = kind
        self.id = id
        self.label = label
    }
}

public struct ContextSourceDescriptor: Codable, Equatable, Sendable {
    public let id: ContextSourceID
    public let owner: String
    public let kind: ContextSourceKind
    public let canonicalLocator: String
    public let authority: ContextAuthority
    public let privacy: ContextPrivacy
    public let permittedSurfaces: Set<ContextSurface>
    public let injectionPolicy: ContextInjectionPolicy

    public init(
        id: ContextSourceID,
        owner: String,
        kind: ContextSourceKind,
        canonicalLocator: String,
        authority: ContextAuthority,
        privacy: ContextPrivacy,
        permittedSurfaces: Set<ContextSurface>,
        injectionPolicy: ContextInjectionPolicy
    ) {
        self.id = id
        self.owner = owner
        self.kind = kind
        self.canonicalLocator = canonicalLocator
        self.authority = authority
        self.privacy = privacy
        self.permittedSurfaces = permittedSurfaces
        self.injectionPolicy = injectionPolicy
    }
}
