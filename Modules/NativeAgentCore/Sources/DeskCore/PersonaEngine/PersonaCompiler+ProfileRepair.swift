import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `PersonaCompiler+ProfileRepair.swift` | Preserve and recheck profile bytes when the saved identity is unavailable |

extension PersonaCompiler {
    package static let profileRepairAction = "persona.recheck_profile"
    package static let profileRepairInstruction = "Call persona.recheck_profile to preserve and recheck the saved profile."
    package static let profileRepairCall = ToolFailureError.call("app", ["action": .string(profileRepairAction)])

    package static func recheckProfile(dataRoot: URL, checkIdentity: @escaping @Sendable (URL) throws -> Void) async throws -> JSONValue {
        let url = dataRoot.appendingPathComponent("memory/profile.json")
        return try await DurableFiles.withFileLock(url) {
            do {
                _ = try Data(contentsOf: url)
            } catch {
                throw ToolFailureError(
                    "The profile bytes could not be read for preservation. Restore read access or recover the user's saved profile from a verified backup. \(error.localizedDescription)",
                    effects: .none, owner: url.path, status: .refused)
            }
            do {
                _ = try configuredNames(dataRoot: dataRoot)
                try checkIdentity(url)
                return .object(["status": .string("ok"), "effects": .string("none"),
                    "detail": .string("The saved profile and configured names read cleanly.")])
            } catch {
                let archive = try DurableFiles.preserveDamagedFile(at: url)
                do {
                    _ = try configuredNames(dataRoot: dataRoot)
                    try checkIdentity(url)
                    return .object(["status": .string("ok"), "effects": .string("occurred"),
                        "preserved": .string(archive.path), "detail": .string("The saved profile now reads cleanly.")])
                } catch {
                    return .object(["status": .string("refused"), "effects": .string("occurred"),
                        "preserved": .string(archive.path), "detail": .string("""
                            The profile still cannot be read: \(error.localizedDescription). Recovering it needs authoritative profile content. The user +                            can choose a verified backup in Trust → Advanced → Backups. The live profile bytes are intact.
                            """)])
                }
            }
        }
    }
}
