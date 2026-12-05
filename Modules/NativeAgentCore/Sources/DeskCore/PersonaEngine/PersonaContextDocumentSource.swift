import Foundation
// Blueprint: | `PersonaContextDocumentSource.swift` | Persona document identity and source generation |

public struct PersonaContextDocumentSource: Sendable, Equatable {
    public let id: String
    public let fileURL: URL
    public let content: String
    public let canonicalOrder: Int
    public let optional: Bool
    public let surfaceOverride: Bool

    public init(
        id: String,
        fileURL: URL,
        content: String,
        canonicalOrder: Int,
        optional: Bool,
        surfaceOverride: Bool
    ) {
        self.id = id
        self.fileURL = fileURL
        self.content = content
        self.canonicalOrder = canonicalOrder
        self.optional = optional
        self.surfaceOverride = surfaceOverride
    }
}
