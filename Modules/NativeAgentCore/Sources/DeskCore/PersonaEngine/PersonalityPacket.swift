import PersistenceCore
// Blueprint: | `PersonalityPacket.swift` | Compiled persona packet and effective identity words |

public struct PersonalityPacket: Sendable, Codable, Equatable {
    public let surface: String
    public let personaKind: String
    public let personaId: String
    public let fingerprint: String
    public let compiledSystemPrompt: String
    public let activeDocs: [String: String]
    public let extras: JSONValue?

    public init(
        surface: String,
        personaKind: String,
        personaId: String,
        fingerprint: String,
        compiledSystemPrompt: String,
        activeDocs: [String: String],
        extras: JSONValue? = nil
    ) {
        self.surface = surface
        self.personaKind = personaKind
        self.personaId = personaId
        self.fingerprint = fingerprint
        self.compiledSystemPrompt = compiledSystemPrompt
        self.activeDocs = activeDocs
        self.extras = extras
    }
}
