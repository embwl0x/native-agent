import Foundation
import NativeAgentShared
import Observation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `OnboardingClient+Identity.swift` | Checked identity, whether a USER held in mind was authored, and the shared manifest/byte writer |
extension OnboardingClient {
    static func nameRefusal(agent: String, user: String) -> OnboardingCompleteResult? {
        if let message = NativeAgentIdentity.nameValidationMessage(agent) {
            return OnboardingCompleteResult(ok: false,
                error: agent.isEmpty ? "missing_agent_name" : "invalid_agent_name", detail: message)
        }
        do { _ = try PersonaEngine.checkedUserName(user) }
        catch {
            return OnboardingCompleteResult(ok: false,
                error: user.isEmpty ? "missing_user_name" : "invalid_user_name", detail: error.localizedDescription)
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
        (try? UserMDGenerator.documentLayout(document).authored) ?? true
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
        let fm = FileManager.default
        if fm.fileExists(atPath: path.path) {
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
                throw OnboardingError.conflict("\(path.path) changed on this Mac after setup began.")
            }
        } else if intent.baseSHA256 != nil {
            throw OnboardingError.conflict("\(path.path) was removed on this Mac after setup began.")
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
