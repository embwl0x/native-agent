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
                throw OnboardingError.ioFailure("A pending persona reset must settle before its identity can be presented.")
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
        let fm = FileManager.default
        let pending = try Self.loadTransactionIfPresent(at: transactionManifestPath, profilePath: profileJSONPath)
        let hasCompletionAnchor = try NativeAgentPublicSafety.checkedOnboardingCompletion(dataRoot: dataRoot)
        let hasExisting = pending != nil || hasCompletionAnchor || held
        let resetRequired = pending == nil && !hasCompletionAnchor && hasExisting
        let profileRepairRequired = pending == nil
            && hasCompletionAnchor
            && !fm.fileExists(atPath: profileJSONPath.path)
        var currentName: String?
        var profileUnreadable: String?
        if let pending {
            currentName = pending.agentName
        } else if hasExisting && !profileRepairRequired && !resetRequired {
            do { currentName = try PersonaCompiler.compileProfile(dataRoot: dataRoot).name }
            catch {
                profileUnreadable = """
                    Setup could not read the saved profile: \(error.localizedDescription). The persona documents are intact. Repair \
                    \(profileJSONPath.path) on the Mac, then check again.
                    """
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
        AbilityOverviewEntry(
            id: "chat",
            title: "Chat with memory",
            detail: "Long-running conversations, recall, corrections, and personality growth."
        ),
        AbilityOverviewEntry(
            id: "projects",
            title: "Build with you",
            detail: "Read approved projects, edit files, run tests, and show results and keep an activity record when access allows."
        ),
        AbilityOverviewEntry(
            id: "mac",
            title: "Use Mac actions",
            detail: "Notifications, Spotlight, Shortcuts, files, shell, and app control with your permission, managed in Trust."
        ),
        AbilityOverviewEntry(
            id: "connectors",
            title: "Connect services",
            detail: "Optional providers and connectors for chat models, Telegram, email, calendar, and more."
        ),
        AbilityOverviewEntry(
            id: "mobile",
            title: "Work from iPhone",
            detail: "Pair the mobile app for chat, approvals, push notifications, inbox, activity, and remote actions."
        ),
        AbilityOverviewEntry(
            id: "improve",
            title: "The agent improves with use",
            detail: "Work is checked and kept in a record you can read."
        ),
    ]
}
