import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `PersonaEngineCheck.swift` | Check the self compiles from mind and the personality profile loads |

public struct PersonaEngineCheck: RepairingDoctorCheck {
    public let id: String = "persona_engine"
    public let title: String = "Persona Engine 2.0"
    private let root: URL?

    public init(root: URL? = nil) {
        self.root = root
    }

    public func run(repair: Bool) async -> CheckResult {
        let engine = root.map { PersonaEngine.isolated(dataRoot: $0) } ?? PersonaEngine()
        let source = "memory/memory.sqlite"
        let dataRoot = await engine.dataRootURL
        guard NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot) else {
            return CheckResult(source: source, id: id, title: title, status: "not needed",
                detail: "Waiting for setup to finish; it writes the agent's persona.")
        }
        do {
            let held = SelfInMind.texts(try await MemoryStore.selfStorage(dataRoot: dataRoot).selfInMind())
            let docs = try await PersonaCompiler(engine: engine).compile(
                surface: "chat", personaOverride: PersonaSelection.current(), held: held
            ).activeDocs
            let hasSoul = docs["SOUL"] != nil
            if !hasSoul {
                return CheckResult(source: source,
                    id: id,
                    title: title,
                    status: "fail",
                    detail: "Persona compiler failed: SOUL is not held in mind.",
                    harm: "The agent's identity is missing from the conversation.",
                    repair: nil
                )
            }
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
            return CheckResult(source: source,
                id: id,
                title: title,
                status: "ok",
                detail: "The self compiled from mind (\(docs.count) documents)."
            )
        } catch {
            return CheckResult(source: source,
                id: id,
                title: title,
                status: "fail",
                detail: "Persona compiler failed: \(error.localizedDescription)",
                harm: "The agent's identity documents cannot be loaded.",
                repair: nil,
                human_action: "Reopen NativeAgent so a missing document is born again, or restore a verified backup."
            )
        }
    }

}
