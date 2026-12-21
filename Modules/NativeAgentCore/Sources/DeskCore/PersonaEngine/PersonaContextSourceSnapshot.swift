import Foundation
// Blueprint: | `PersonaContextSourceSnapshot.swift` | Checked persona source snapshot: the compiled packet and the held documents it came from |

public struct PersonaContextSourceSnapshot: Sendable, Equatable {
    public let packet: PersonalityPacket
    public let documents: [PersonaContextDocumentSource]

    public init(
        packet: PersonalityPacket,
        documents: [PersonaContextDocumentSource]
    ) {
        self.packet = packet
        self.documents = documents
    }
}
