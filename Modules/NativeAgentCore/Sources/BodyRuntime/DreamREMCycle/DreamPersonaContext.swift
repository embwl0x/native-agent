import Foundation
import NativeAgentCore
import DeskCore
import MindCore
// Blueprint: | `DreamPersonaContext.swift` | Read checked persona inputs and render shared dream and REM context |

/// Use the live compiler's checked persona selection so dream context and USER projection share its authority.
func readDreamPersonaDocs(
    dataRoot: URL, personaRoot: URL, surface: String, preview: Bool
) async throws -> [String: String] {
    let compiler = PersonaCompiler(
        engine: SwiftNativePersonaEngine(root: personaRoot, dataRoot: dataRoot)
    )
    let snapshot = try await compiler.contextSourceSnapshot(surface: surface)
    let userCore: [String]
    if try !MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot) {
        userCore = []
    } else if preview {
        // Unreadable preview input cannot become an empty self section; successful reads assemble the same admitted prompt.
        userCore = try await SwiftNativeMemoryV2.resolvedOwner(dataRoot: dataRoot).userPromptCore(surface: "chat", preview: true)
    } else {
        userCore = try await SwiftNativeMemoryV2.userCoreForBackground(dataRoot: dataRoot)
    }
    var docs: [String: String] = [:]
    for id in ["SOUL", "VOICE", "GROWTH", "USER", "AGENTS"] {
        let raw = snapshot.packet.activeDocs[id] ?? ""
        switch id {
        case "USER": docs["\(id).md"] = UserMDAutogenMarkers.promptText(raw, userMemoryCore: userCore)
        default: docs["\(id).md"] = raw
        }
    }
    return docs
}

func renderDreamPersonaDocs(_ docs: [String: String]) -> String {
    ["SOUL.md", "VOICE.md", "GROWTH.md", "USER.md", "AGENTS.md"].map { name in
        let raw = docs[name] ?? ""
        let body = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(empty)" : raw
        return "--- \(name) ---\n\(body)"
    }.joined(separator: "\n\n")
}
