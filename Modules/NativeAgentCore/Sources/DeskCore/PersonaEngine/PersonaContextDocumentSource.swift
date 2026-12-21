import Foundation
// Blueprint: | `PersonaContextDocumentSource.swift` | Persona document identity, the persona that holds it, and its text |

public struct PersonaContextDocumentSource: Sendable, Equatable {
    public let id: String
    public let persona: String
    public let content: String
    public let canonicalOrder: Int
    public let surfaceOverride: Bool

    public init(
        id: String,
        persona: String,
        content: String,
        canonicalOrder: Int,
        surfaceOverride: Bool
    ) {
        self.id = id
        self.persona = persona
        self.content = content
        self.canonicalOrder = canonicalOrder
        self.surfaceOverride = surfaceOverride
    }
}
