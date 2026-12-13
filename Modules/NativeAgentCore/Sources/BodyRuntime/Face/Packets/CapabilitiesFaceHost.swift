import Foundation
// Blueprint: | `CapabilitiesFaceHost.swift` | Mac effects supplied for capability rows |

@MainActor public protocol CapabilitiesFaceHost {
    func chooseSenseDestination(name: String) async throws -> URL?
    func buildSkillInChat() async throws -> String
}
