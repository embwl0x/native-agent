import Foundation
import NativeAgentShared
import Observation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `OnboardingClient+Identity.swift` | Checked identity, whether a USER held in mind was authored, and the shared manifest/byte writer |
extension OnboardingClient {
    static func identityRefusal(agent: String, user: String, personaType: String) -> OnboardingCompleteResult? {
        if let message = NativeAgentIdentity.nameValidationMessage(agent) {
            return OnboardingCompleteResult(ok: false,
                error: agent.isEmpty ? "missing_agent_name" : "invalid_agent_name", detail: message)
        }
        do { _ = try PersonaEngine.checkedUserName(user) }
        catch {
            return OnboardingCompleteResult(ok: false,
                error: user.isEmpty ? "missing_user_name" : "invalid_user_name", detail: error.localizedDescription)
        }
        guard PersonaTemplates.validTypes.contains(personaType) else {
            return OnboardingCompleteResult(ok: false, error: "invalid_persona_type")
        }
        return nil
    }
    static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.path
    }
    static func identityHash(
        agentName: String,
        personaType: String,
        userName: String,
        earlierPersonaRoot: URL? = nil,
        profilePath: URL
    ) -> String {
        let components = ["onboarding-v1", agentName, personaType, userName]
            + (earlierPersonaRoot.map { [canonicalPath($0)] } ?? []) + [canonicalPath(profilePath)]
        return SHA256Hex.of(Data(components.joined(separator: "\u{0}").utf8))
    }
    static func userAuthored(_ document: String) -> Bool {
        (try? UserPicture.documentLayout(document).authored) ?? true
    }
    static func readTransaction<Manifest: Decodable>(_ type: Manifest.Type, at path: URL, label: String) throws -> Manifest? {
        guard try NativeAgentPublicSafety.onboardingEntryExists(at: path) else { return nil }
        let data: Data
        do { data = try Data(contentsOf: path) }
        catch { throw OnboardingError.ioFailure("read \(label) failed: \(error.localizedDescription)") }
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw OnboardingError.ioFailure("\(label) is malformed; preserving it for recovery") }
    }
    static func writeTransaction<Manifest: Encodable>(
        _ manifest: Manifest,
        to path: URL,
        encodingContext: String
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(manifest)
        } catch {
            throw OnboardingError.ioFailure(
                "encode \(encodingContext) failed: \(error.localizedDescription)"
            )
        }
        try NativeAgentPublicSafety.publishOnboardingIntent {
            try atomicWriteData(data, to: path)
        }
    }
    static func ensureCommitted(_ intent: OnboardingTargetIntent, to path: URL) throws {
        if try NativeAgentPublicSafety.onboardingEntryExists(at: path) {
            let current: Data
            do {
                current = try Data(contentsOf: path)
            } catch {
                throw OnboardingError.ioFailure("read \(path.lastPathComponent) during onboarding recovery failed")
            }
            let currentHash = SHA256Hex.of(current)
            if currentHash == intent.sha256 {
                try DurableFiles.syncDirectory(path.deletingLastPathComponent())
                return
            }
            guard let base = intent.baseSHA256, currentHash == base else {
                let changed = intent.role == "profile" ? "Our saved names" : "The setup record"
                throw OnboardingError.conflict("\(changed) changed after setup began.")
            }
        } else if intent.baseSHA256 != nil {
            throw OnboardingError.conflict("Our saved names went missing after setup began.")
        }
        if intent.role == "profile" {
            do { try PersonaEngine.atomicWriteText(intent.content, to: path) }
            catch { throw OnboardingError.ioFailure("write \(path.lastPathComponent) failed: \(error.localizedDescription)") }
        } else {
            try atomicWriteText(intent.content, to: path)
        }
        let committed = try Data(contentsOf: path)
        guard SHA256Hex.of(committed) == intent.sha256 else {
            throw OnboardingError.ioFailure("\(path.lastPathComponent) failed post-write verification")
        }
    }
    static func atomicWriteText(_ content: String, to path: URL) throws {
        try atomicWriteData(Data(content.utf8), to: path)
    }
    static func atomicWriteData(_ data: Data, to path: URL) throws {
        do {
            try DurableFiles.writeDataAtomicDurable(data, to: path)
        } catch {
            throw OnboardingError.ioFailure("write \(path.lastPathComponent) failed: \(error.localizedDescription)")
        }
    }
    static func makeProfileUpdatePlan(
        profilePath: URL, agentName: String, personaType: String, userName: String
    ) throws -> (content: String, baseSHA256: String?) {
        do {
            return try PersonaEngine.onboardingProfileUpdate(
                profilePath: profilePath, agentName: agentName, personaType: personaType, userName: userName)
        } catch let PersonaWriteError.ioFailure(detail) {
            throw OnboardingError.ioFailure(detail)
        }
    }
}
