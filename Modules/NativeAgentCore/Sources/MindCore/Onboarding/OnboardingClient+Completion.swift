import Foundation
import NativeAgentShared
import Observation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `OnboardingClient+Completion.swift` | The completion intent: the self is born in mind and the profile written before the sentinel, then the intent clears |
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
                profilePath: profileJSONPath
            )
            let manifest: OnboardingTransactionManifest
            if let pending = try Self.loadTransactionIfPresent(at: manifestPath, profilePath: profileJSONPath) {
                guard pending.identityHash == requestedIdentityHash else {
                    return OnboardingCompleteResult(
                        ok: false,
                        error: "onboarding_in_progress",
                        detail: "A different onboarding identity is pending recovery. Resume it or reset onboarding first."
                    )
                }
                manifest = pending
            } else {
                guard try await !selfHeldInMind() else {
                    return OnboardingCompleteResult(
                        ok: false,
                        error: "persona_already_exists",
                        detail: "An agent's self is already held here. Start setup over to set it aside before trying again."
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
                let personaTargets = PersonaEngine.onboardingPersonaDocuments.map { ($0.role, $0.seed(docs), String?.none) }
                let staged = personaTargets + [
                    ("profile", profilePlan.content, profilePlan.baseSHA256),
                    ("sentinel", sentinelBody, nil),
                ]
                manifest = OnboardingTransactionManifest(
                    schemaVersion: Self.currentCompletionVersion,
                    transactionID: UUID().uuidString.lowercased(),
                    createdAt: NativeTimestampFormat.fractionalZulu(Date()),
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
            guard let manifest = try Self.loadTransactionIfPresent(at: manifestPath, profilePath: profileJSONPath) else {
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
        let intents = Dictionary(uniqueKeysWithValues: manifest.targets.map { ($0.role, $0) })
        let mind = try await MemoryStore.selfStorage(dataRoot: dataRoot)
        do {
            let roles = Self.completionRoles(version: manifest.schemaVersion)
            for role in roles where intents[role] == nil {
                throw OnboardingError.ioFailure("onboarding transaction missing required target '\(role)'")
            }
            try await mind.changeSelf(
                documents: roles.filter { $0 != "profile" }.map { $0.uppercased() }, by: .agent, origin: "genesis", reason: "born"
            ) { document, current in
                let role = document.lowercased()
                guard let intent = intents[role] else {
                    throw OnboardingError.ioFailure("onboarding transaction missing required target '\(role)'")
                }
                guard let current, current != intent.content, role != "user" || Self.userAuthored(current) else {
                    return intent.content
                }
                throw OnboardingError.conflict("\(document) changed in mind after setup began.")
            }
            if let profile = intents["profile"], roles.contains("profile") {
                try await DurableFiles.withFileLock(profileJSONPath) { [profileJSONPath] in
                    try Self.ensureCommitted(profile, to: profileJSONPath)
                }
            }
            guard let sentinelIntent = intents["sentinel"] else {
                throw OnboardingError.ioFailure("onboarding transaction missing completion sentinel")
            }
            let sentinelURL = dataRoot.appendingPathComponent(NativeAgentPublicSafety.completionMarkerPath)
            try await DurableFiles.withFileLock(sentinelURL) {
                try Self.ensureCommitted(sentinelIntent, to: sentinelURL)
            }
        } catch OnboardingError.conflict(let changed) {
            return OnboardingCompleteResult(ok: false, error: "onboarding_conflict", detail: changed
                + " Setup will not overwrite it. Start setup over to begin again; what the agent held stays in its self's history.")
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
              manifest.profilePath == canonicalPath(profilePath) else {
            throw OnboardingError.ioFailure("onboarding transaction belongs to a different root or schema")
        }
        let dataRoot = profilePath.deletingLastPathComponent().deletingLastPathComponent()
        let identities = [nil, PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)].map {
            identityHash(
                agentName: manifest.agentName, personaType: manifest.personaType, userName: manifest.userName,
                earlierPersonaRoot: $0, profilePath: profilePath)
        }
        guard identities.contains(manifest.identityHash) else {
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
