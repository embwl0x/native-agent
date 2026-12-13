import Foundation
import NativeAgentShared
import Observation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `OnboardingClient+Completion.swift` | intent verifies persona bytes before the sentinel |
extension OnboardingClient {
    struct OnboardingTargetIntent: Codable, Sendable {
        let role: String
        let content: String
        let sha256: String
        let baseSHA256: String?
    }
    struct OnboardingTransactionManifest: Codable, Sendable {
        let schemaVersion: Int
        let transactionID: String
        let createdAt: String
        let personaRoot: String
        let profilePath: String
        let identityHash: String
        let agentName: String
        let personaType: String
        let userName: String
        let targets: [OnboardingTargetIntent]
    }
    private static let completionVersions = Set(PersonaEngine.onboardingPersonaDocuments.map { $0.sinceVersion }).union([1])
    private static let currentCompletionVersion = completionVersions.reduce(1, max)

    private static func completionRoles(version: Int) -> [String] {
        PersonaEngine.onboardingPersonaDocuments.filter { $0.sinceVersion <= version }.map { $0.role } + ["profile"]
    }
    var transactionManifestPath: URL {
        dataRoot.appendingPathComponent(NativeAgentPublicSafety.completionIntentPath)
    }
    @concurrent public func completeOnboarding(payload: OnboardingCompletePayload) async throws -> OnboardingCompleteResult {
        let agentName = payload.agentName.trimmingCharacters(in: .whitespacesAndNewlines)
        let userName = payload.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        let personaType = payload.personaType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let refusal = Self.nameRefusal(agent: agentName, user: userName) { return refusal }
        if !PersonaTemplates.validTypes.contains(personaType) {
            return OnboardingCompleteResult(ok: false, error: "invalid_persona_type")
        }
        let manifestPath = transactionManifestPath
        return try await DurableFiles.withFileLock(manifestPath) {
            try await reconcilePendingResetLocked()
            let requestedIdentityHash = Self.identityHash(
                agentName: agentName,
                personaType: personaType,
                userName: userName,
                personaRoot: personaRoot,
                profilePath: profileJSONPath
            )
            let manifest: OnboardingTransactionManifest
            if let pending = try Self.loadTransactionIfPresent(
                at: manifestPath,
                personaRoot: personaRoot,
                profilePath: profileJSONPath
            ) {
                guard pending.identityHash == requestedIdentityHash else {
                    return OnboardingCompleteResult(
                        ok: false,
                        error: "onboarding_in_progress",
                        detail: "A different onboarding identity is pending recovery. Resume it or reset onboarding first."
                    )
                }
                manifest = pending
            } else {
                let allTargets = Self.expectedTargetURLs(
                    personaRoot: personaRoot,
                    profilePath: profileJSONPath,
                    dataRoot: dataRoot
                )
                guard let userPath = allTargets["user"] else { throw OnboardingError.ioFailure("The persona target catalog is incomplete.") }
                let preexisting = allTargets
                    .filter { $0.key != "profile" && $0.key != "user" }
                    .contains { FileManager.default.fileExists(atPath: $0.value.path) }
                guard case let .replaceable(userBaseSHA256) = try Self.classifyUserDoc(at: userPath), !preexisting else {
                    return OnboardingCompleteResult(
                        ok: false,
                        error: "persona_already_exists",
                        detail: "Personality documents already exist. Start setup over to back them up before trying again."
                    )
                }
                let docs: PersonaTemplates.Docs
                do {
                    docs = try PersonaTemplates.generate(
                        name: agentName,
                        personaType: personaType,
                        userName: userName
                    )
                } catch let e as OnboardingError {
                    return OnboardingCompleteResult(ok: false, error: "template_error", detail: e.errorDescription ?? "")
                } catch {
                    return OnboardingCompleteResult(ok: false, error: "template_error", detail: String(describing: error))
                }
                let profilePlan = try Self.makeProfileUpdatePlan(
                    profilePath: profileJSONPath,
                    agentName: agentName,
                    personaType: personaType,
                    userName: userName
                )
                let sentinelBody = NativeAgentPublicSafety.completionMarkerBody()
                let personaTargets = PersonaEngine.onboardingPersonaDocuments.map {
                    ($0.role, $0.seed(docs), $0.role == "user" ? userBaseSHA256 : nil)
                }
                let staged = personaTargets + [
                    ("profile", profilePlan.content, profilePlan.baseSHA256),
                    ("sentinel", sentinelBody, nil),
                ]
                manifest = OnboardingTransactionManifest(
                    schemaVersion: Self.currentCompletionVersion,
                    transactionID: UUID().uuidString.lowercased(),
                    createdAt: NativeTimestampFormat.fractionalZulu(Date()),
                    personaRoot: Self.canonicalPath(personaRoot),
                    profilePath: Self.canonicalPath(profileJSONPath),
                    identityHash: requestedIdentityHash,
                    agentName: agentName,
                    personaType: personaType,
                    userName: userName,
                    targets: staged.map {
                        OnboardingTargetIntent(role: $0.0, content: $0.1, sha256: SHA256Hex.of(Data($0.1.utf8)), baseSHA256: $0.2)
                    }
                )
                try Self.writeTransaction(manifest, to: manifestPath, encodingContext: "onboarding transaction")
            }
            return try await commitPreparedTransaction(
                manifest,
                manifestPath: manifestPath
            )
        }
    }
    @concurrent public func resumePendingOnboarding() async throws -> OnboardingCompleteResult {
        let manifestPath = transactionManifestPath
        return try await DurableFiles.withFileLock(manifestPath) {
            try await reconcilePendingResetLocked()
            guard let manifest = try Self.loadTransactionIfPresent(
                at: manifestPath,
                personaRoot: personaRoot,
                profilePath: profileJSONPath
            ) else {
                return OnboardingCompleteResult(
                    ok: false,
                    error: "no_pending_onboarding",
                    detail: "No interrupted onboarding transaction is available to resume."
                )
            }
            return try await commitPreparedTransaction(
                manifest,
                manifestPath: manifestPath
            )
        }
    }
    private func commitPreparedTransaction(
        _ manifest: OnboardingTransactionManifest,
        manifestPath: URL
    ) async throws -> OnboardingCompleteResult {
        try ensureDirectoryExists(personaRoot)
        let targetURLs = Self.expectedTargetURLs(
            personaRoot: personaRoot,
            profilePath: profileJSONPath,
            dataRoot: dataRoot
        )
        let intents = Dictionary(uniqueKeysWithValues: manifest.targets.map { ($0.role, $0) })
        do {
            for role in Self.completionRoles(version: manifest.schemaVersion) {
                guard let intent = intents[role], let target = targetURLs[role] else {
                    throw OnboardingError.ioFailure("onboarding transaction missing required target '\(role)'")
                }
                try await DurableFiles.withFileLock(target) {
                    try Self.ensureCommitted(intent, to: target)
                }
            }
            guard let sentinelIntent = intents["sentinel"], let sentinelURL = targetURLs["sentinel"] else {
                throw OnboardingError.ioFailure("onboarding transaction missing completion sentinel")
            }
            try await DurableFiles.withFileLock(sentinelURL) {
                try Self.ensureCommitted(sentinelIntent, to: sentinelURL)
            }
        } catch OnboardingError.conflict(let changed) {
            return OnboardingCompleteResult(ok: false, error: "onboarding_conflict", detail: changed
                + " Setup will not overwrite it. Start setup over to begin again; the persona files on this Mac are backed up first.")
        }
        do {
            try FileManager.default.removeItem(at: manifestPath)
            try DurableFiles.syncDirectory(manifestPath.deletingLastPathComponent())
        } catch {
            throw OnboardingError.ioFailure("clear onboarding transaction failed: \(error.localizedDescription)")
        }
        return OnboardingCompleteResult(
            ok: true,
            agentName: manifest.agentName,
            personaType: manifest.personaType,
            userName: manifest.userName
        )
    }
    static func loadTransactionIfPresent(
        at path: URL,
        personaRoot: URL,
        profilePath: URL
    ) throws -> OnboardingTransactionManifest? {
        guard try NativeAgentPublicSafety.onboardingEntryExists(at: path) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch {
            throw OnboardingError.ioFailure("read onboarding transaction failed: \(error.localizedDescription)")
        }
        let manifest: OnboardingTransactionManifest
        do {
            manifest = try JSONDecoder().decode(OnboardingTransactionManifest.self, from: data)
        } catch {
            throw OnboardingError.ioFailure("onboarding transaction is malformed; preserving it for recovery")
        }
        guard completionVersions.contains(manifest.schemaVersion),
              manifest.personaRoot == canonicalPath(personaRoot),
              manifest.profilePath == canonicalPath(profilePath) else {
            throw OnboardingError.ioFailure("onboarding transaction belongs to a different root or schema")
        }
        let expectedIdentity = identityHash(
            agentName: manifest.agentName,
            personaType: manifest.personaType,
            userName: manifest.userName,
            personaRoot: personaRoot,
            profilePath: profilePath
        )
        guard manifest.identityHash == expectedIdentity else {
            throw OnboardingError.ioFailure("onboarding transaction identity evidence does not match")
        }
        let requiredRoles = Set(completionRoles(version: manifest.schemaVersion) + ["sentinel"])
        let roles = manifest.targets.map(\.role)
        guard manifest.targets.count == requiredRoles.count,
              Set(roles) == requiredRoles,
              Set(roles).count == roles.count else {
            throw OnboardingError.ioFailure("onboarding transaction target set is invalid")
        }
        for target in manifest.targets {
            guard SHA256Hex.of(Data(target.content.utf8)) == target.sha256 else {
                throw OnboardingError.ioFailure("onboarding transaction hash mismatch for '\(target.role)'")
            }
        }
        return manifest
    }
}
