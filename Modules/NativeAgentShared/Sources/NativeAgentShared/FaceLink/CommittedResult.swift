// Blueprint: | `CommittedResult.swift` | Committed operation receipt with failure evidence |

public struct CommittedResult: Codable, Sendable, Equatable {
    public var identities: [String]
    public var value: PartFace.Value
    public var revision: String?
    public var effects: FaceEffects
    public var publicationFailure: WireFailure?
    public init(identities: [String], value: PartFace.Value, revision: String?, effects: FaceEffects, publicationFailure: WireFailure?) {
        self.identities = identities
        self.value = value
        self.revision = revision
        self.effects = effects
        self.publicationFailure = publicationFailure
    }
}
