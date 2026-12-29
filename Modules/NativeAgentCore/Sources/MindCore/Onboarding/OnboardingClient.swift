import Foundation
import NativeAgentShared
import Observation
import CryptoKit
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `OnboardingClient.swift` | Onboarding client roots, start verdict and ability catalog |
public struct OnboardingClient: Sendable {
    let dataRoot: URL
    let profileJSONPath: URL
    public init(dataRoot: URL? = nil) {
        let resolvedDataRoot = dataRoot ?? PersistenceCore.defaultDataRoot()
        self.dataRoot = resolvedDataRoot
        self.profileJSONPath = resolvedDataRoot
            .appendingPathComponent("memory", isDirectory: true)
            .appendingPathComponent("profile.json")
    }
    public func startOnboarding() async throws -> OnboardingStartResult {
        return try await DurableFiles.withFileLock(transactionManifestPath) {
            try await reconcilePendingResetLocked()
            return try await inspectOnboardingLocked()
        }
    }

    @concurrent public func readOnboarding() async throws -> OnboardingStartResult {
        try await DurableFiles.withFileLock(transactionManifestPath) {
            guard try Self.loadResetTransactionIfPresent(at: resetTransactionManifestPath, dataRoot: dataRoot) == nil else {
                throw OnboardingError.ioFailure("I’m still starting setup over. Try again when that finishes.")
            }
            return try await inspectOnboardingLocked()
        }
    }

    func selfHeldInMind() async throws -> Bool {
        let storage = try await MemoryStore.selfStorage(dataRoot: dataRoot)
        return SelfInMind.texts(try await storage.selfInMind()).values.contains { documents in
            documents.contains { $0.key != "USER" || Self.userAuthored($0.value) }
        }
    }

    private func inspectOnboardingLocked() async throws -> OnboardingStartResult {
        let held = try await selfHeldInMind()
        let pending = try Self.loadTransactionIfPresent(at: transactionManifestPath, profilePath: profileJSONPath)
        let hasCompletionAnchor = try NativeAgentPublicSafety.checkedOnboardingCompletion(dataRoot: dataRoot)
        let hasExisting = pending != nil || hasCompletionAnchor || held
        let resetRequired = pending == nil && !hasCompletionAnchor && hasExisting
        var profileRepairRequired = false
        var currentName: String?
        var profileUnreadable: String?
        if let pending {
            currentName = pending.agentName
        } else if hasCompletionAnchor {
            do {
                if try NativeAgentPublicSafety.onboardingEntryExists(at: profileJSONPath) {
                    currentName = try PersonaCompiler.compileProfile(dataRoot: dataRoot).name
                } else {
                    profileRepairRequired = true
                }
            } catch {
                nativeLog("[setup] saved profile unreadable: %@", NativeAppSecretRedactor.redactText(error.localizedDescription))
                profileUnreadable = "I can’t read our saved names. I left them in place. Check that I can open profile.json, then try again."
            }
        }
        return OnboardingStartResult(
            hasExisting: hasExisting,
            currentPersonaName: currentName,
            abilityOverview: Self.abilityOverview,
            pendingRecovery: pending != nil,
            resetRequired: resetRequired,
            profileRepairRequired: profileRepairRequired,
            profileUnreadable: profileUnreadable
        )
    }
    public static let abilityOverview: [AbilityOverviewEntry] = [
        .init(id: "chat", title: "Pick up where we left off", detail: "Tell me what to remember or correct."),
        .init(id: "projects", title: "Work on a file", detail: "Attach a document and ask me to turn it into a checklist."),
        .init(id: "mac", title: "Use your Mac", detail: "I can find files and work in apps. You choose what I can do in Trust."),
        .init(id: "connectors", title: "Plan your day", detail: "Ask me to find time between meetings or draft a reply to an email."),
        .init(id: "mobile", title: "Take me with you", detail: "Pair your iPhone to chat and answer requests while you’re away."),
        .init(id: "improve", title: "Check my work", detail: "You can see what I did and tell me what to change.")
    ]
}
