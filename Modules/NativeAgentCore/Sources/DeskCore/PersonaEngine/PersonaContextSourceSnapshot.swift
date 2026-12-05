import Foundation
// Blueprint: | `PersonaContextSourceSnapshot.swift` | Checked persona source snapshot |

public struct PersonaContextSourceSnapshot: Sendable, Equatable {
    public let packet: PersonalityPacket
    public let personaRoot: URL
    public let activePersonaDirectory: URL?
    public let documents: [PersonaContextDocumentSource]
    public let watchedDirectories: [URL]

    public init(
        packet: PersonalityPacket,
        personaRoot: URL,
        activePersonaDirectory: URL?,
        documents: [PersonaContextDocumentSource],
        watchedDirectories: [URL]
    ) {
        self.packet = packet
        self.personaRoot = personaRoot
        self.activePersonaDirectory = activePersonaDirectory
        self.documents = documents
        self.watchedDirectories = watchedDirectories
    }
}
