import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `PersonaEngineCheck.swift` | Check persona compilation, profile and genesis |

/// Use the turn/context compile owner so Doctor cannot invent a different persona-health verdict.
public struct PersonaEngineCheck: RepairingDoctorCheck {
    public let id: String = "persona_engine"
    public let title: String = "Persona Engine 2.0"
    private let root: URL?

    public init(root: URL? = nil) {
        self.root = root
    }

    public func run(repair: Bool) async -> CheckResult {
        let engine = root.map { SwiftNativePersonaEngine.isolated(dataRoot: $0) } ?? SwiftNativePersonaEngine()
        let rootPath = await engine.personaRoot.path
        let dataRoot = await engine.dataRootURL
        // Before setup finishes there is no agent and so no persona: its absence is not a fault, and setup writes it.
        guard NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot) else {
            return CheckResult(source: rootPath, id: id, title: title, status: "not needed",
                detail: "Waiting for setup to finish; it writes the agent's persona.")
        }
        do {
            let docs = try await PersonaCompiler(engine: engine).compile(
                surface: "chat", personaOverride: PersonaSelection.current()
            ).activeDocs
            let hasSoul = docs["SOUL"] != nil
            if !hasSoul {
                return CheckResult(source: rootPath + "/SOUL.md",
                    id: id,
                    title: title,
                    status: "fail",
                    detail: "Persona compiler failed: SOUL.md is absent from \(rootPath)",
                    harm: "The agent's identity is missing from the conversation.",
                    repair: nil
                )
            }
            // Setup finished: require the saved profile to compile; Doctor never invents missing identity.
            let profileURL = dataRoot
                .appendingPathComponent("memory", isDirectory: true)
                .appendingPathComponent("profile.json")
            do {
                guard try profileURL.checkResourceIsReachable() else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                _ = try PersonaCompiler.compileProfile(dataRoot: dataRoot)
            } catch {
                return CheckResult(source: profileURL.path,
                    id: id,
                    title: title,
                    status: "fail",
                    detail: """
                        Onboarding completed on this Mac but the saved personality profile at \(profileURL.path) is unavailable: \
                        \(error.localizedDescription)
                        """,
                    harm: "The agent's configured identity cannot be loaded reliably.",
                    human_action: """
                        Open Trust → Advanced → Backups, select a verified backup containing memory/profile.json, then choose Restore → Restore \
                        backup to recover the configured names.
                        """,
                    ask: .permission
                )
            }
            return CheckResult(source: rootPath,
                id: id,
                title: title,
                status: "ok",
                detail: "Persona docs loaded (\(docs.count) entries) from \(rootPath)."
            )
        } catch {
            return CheckResult(source: rootPath,
                id: id,
                title: title,
                status: "fail",
                detail: "Persona compiler failed: \(error.localizedDescription)",
                harm: "The agent's identity documents cannot be loaded.",
                repair: nil,
                human_action: """
                    Preserve existing persona bytes and restore or repair the named unreadable document. Compilation creates checked-missing \
                    SOUL, VOICE, USER, GROWTH or AGENTS from their shared onboarding templates only after completed onboarding and a checked \
                    profile.
                    """
            )
        }
    }

}
