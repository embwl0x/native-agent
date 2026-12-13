import Foundation
import NativeAgentShared
import Observation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `OnboardingClient+Identity.swift` | Checked identity and shared manifest/byte writer; profile and USER publication use their domain owners |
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
        personaRoot: URL,
        profilePath: URL
    ) -> String {
        let components = [
            "onboarding-v1",
            agentName,
            personaType,
            userName,
            canonicalPath(personaRoot),
            canonicalPath(profilePath),
        ]
        return SHA256Hex.of(Data(components.joined(separator: "\u{0}").utf8))
    }
    enum UserDocShape: Equatable {
        case replaceable(baseSHA256: String?)
        case authored
    }
    static func classifyUserDoc(at path: URL) throws -> UserDocShape {
        let data: Data
        do { data = try Data(contentsOf: path) }
        catch let error as CocoaError where error.isFileAbsent { return .replaceable(baseSHA256: nil) }
        catch { throw OnboardingError.ioFailure("read \(path.path) failed: \(error.localizedDescription)") }
        guard let document = String(validating: data, as: UTF8.self) else {
            throw OnboardingError.ioFailure("read \(path.path) failed: invalid UTF-8")
        }
        do {
            if try UserMDGenerator.documentLayout(document).authored { return .authored }
            return .replaceable(baseSHA256: SHA256Hex.of(data))
        } catch UserMDGeneratorError.damagedExistingDocument {
            return .authored
        }
    }
    static func expectedTargetURLs(
        personaRoot: URL,
        profilePath: URL,
        dataRoot: URL
    ) -> [String: URL] {
        var targets = Dictionary(uniqueKeysWithValues: PersonaEngine.onboardingPersonaDocuments.map {
            ($0.role, personaRoot.appendingPathComponent($0.filename))
        })
        targets["profile"] = profilePath
        targets["sentinel"] = dataRoot.appendingPathComponent(NativeAgentPublicSafety.completionMarkerPath)
        return targets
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
        if intent.role == "profile" || intent.role == "user" {
            do {
                if intent.role == "user" {
                    try UserMDGenerator.atomicReplaceIfChanged(intent.content, existingBytes: nil, at: path)
                } else {
                    try PersonaEngine.atomicWriteText(intent.content, to: path)
                }
            }
            catch { throw OnboardingError.ioFailure("write \(path.lastPathComponent) failed: \(error.localizedDescription)") }
        } else {
            try atomicWriteText(intent.content, to: path)
        }
        let committed = try Data(contentsOf: path)
        guard SHA256Hex.of(committed) == intent.sha256 else {
            throw OnboardingError.ioFailure("\(path.lastPathComponent) failed post-write verification")
        }
    }
    static func utcStamp() -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        return String(format: "%04d%02d%02dT%02d%02d%02dZ",
                      comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1,
                      comps.hour ?? 0, comps.minute ?? 0, comps.second ?? 0)
    }
    func ensureDirectoryExists(_ dir: URL) throws {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw OnboardingError.ioFailure("mkdir \(dir.path) failed: \(error.localizedDescription)")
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
