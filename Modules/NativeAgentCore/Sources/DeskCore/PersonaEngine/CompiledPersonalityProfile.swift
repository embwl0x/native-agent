import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CompiledPersonalityProfile.swift` | Checked personality profile and Shared projection |

public struct CompiledPersonalityProfile: Sendable, Equatable {
    public let schemaVersion: Int
    public let personaEngineVersion: String
    public let name: String
    public let personaKind: String
    public let traits: PersonalityTraits
    public let updatedAt: String

    /// Round-trip unknown profile keys losslessly without letting them replace typed fields.
    public let extras: [String: JSONValue]

    public init(
        schemaVersion: Int,
        personaEngineVersion: String,
        name: String,
        personaKind: String,
        traits: PersonalityTraits,
        updatedAt: String,
        extras: [String: JSONValue] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.personaEngineVersion = personaEngineVersion
        self.name = name
        self.personaKind = personaKind
        self.traits = traits
        self.updatedAt = updatedAt
        self.extras = extras
    }

    /// Only explicit onboarding or repair input may create identity.
    package static func genesis(name: String, personaKind: String) -> CompiledPersonalityProfile {
        CompiledPersonalityProfile(
            schemaVersion: 2, personaEngineVersion: "2.0", name: name,
            personaKind: personaKind,
            traits: PersonalityTraits(
                warmth: 0.45, directness: 0.82, humor: 0.12, proactivity: 0.78,
                rigor: 0.86, autonomy: 0.82, creativity: 0.58, brevity: 0.74),
            updatedAt: NativeTimestampFormat.fractionalZulu(Date()))
    }

}

extension CompiledPersonalityProfile {
    public var sharedProfile: PersonalityProfile {
        PersonalityProfile(
            schemaVersion: schemaVersion,
            personaEngineVersion: personaEngineVersion,
            name: name,
            personaKind: personaKind,
            traits: traits,
            updatedAt: updatedAt.isEmpty ? nil : updatedAt,
            userName: extras["userName"]?.stringValue
        )
    }
}
