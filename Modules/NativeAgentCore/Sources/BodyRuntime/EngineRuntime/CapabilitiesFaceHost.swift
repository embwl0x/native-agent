import Foundation
// Blueprint: | `CapabilitiesFaceHost.swift` | Mac effects supplied for capability rows |

/// The Mac's own controls behind Capabilities rows: a save panel and the chat message box. A person answers these, never an agent's payload.
@MainActor public protocol CapabilitiesFaceHost {
    func chooseSenseDestination(name: String) async throws -> URL?
    func buildSkillInChat() async throws -> String
}
