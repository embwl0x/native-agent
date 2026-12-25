import Foundation
import NativeAgentCore
import DeskCore
import MindCore
// Blueprint: | `DreamPersonaContext.swift` | Read the held persona and render the shared dream and REM context |

func readDreamPersonaDocs(
    dataRoot: URL, personaRoot: URL, surface: String, preview: Bool
) async throws -> (prompt: String, texts: [String: String]) {
    let held = SelfInMind.texts(try await MemoryStore.selfStorage(dataRoot: dataRoot).selfInMind())
    let packet = try await PersonaCompiler(
        engine: PersonaEngine(root: personaRoot, dataRoot: dataRoot)
    ).compile(surface: surface, held: held)
    let userCore: UserPicture?
    if try !MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot) {
        userCore = nil
    } else if preview {
        userCore = try await MemoryStore.resolvedOwner(dataRoot: dataRoot).userPromptCore(surface: "chat", preview: true)
    } else {
        userCore = try await MemoryStore.userCoreForBackground(dataRoot: dataRoot)
    }
    return (PersonaCompiler.render(packet.activeDocs, .dream(userMemoryCore: userCore)), packet.activeDocs)
}
