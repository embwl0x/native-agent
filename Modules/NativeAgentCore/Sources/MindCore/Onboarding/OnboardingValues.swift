import Foundation
import NativeAgentShared
import Observation
import CryptoKit
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `OnboardingValues.swift` | Onboarding payload, result and recovery verdict vocabulary |
public struct AbilityOverviewEntry: Sendable, Equatable {
    public let id: String
    public let title: String
    public let detail: String
    public init(id: String, title: String, detail: String) {
        self.id = id
        self.title = title
        self.detail = detail
    }
}
public struct OnboardingStartResult: Sendable, Equatable {
    public func disposition(buildFailed: Bool) -> OnboardingDisposition {
        if pendingRecovery { return .resume }
        if profileRepairRequired { return .repairProfile }
        if profileUnreadable != nil { return .profileUnreadable }
        if resetRequired { return .reset }
        if hasExisting { return buildFailed ? .blockedNeedsReset : .alreadyOnboarded }
        return .fresh
    }
    public let hasExisting: Bool
    public let currentPersonaName: String?
    public let abilityOverview: [AbilityOverviewEntry]
    public let pendingRecovery: Bool
    public let resetRequired: Bool
    public let profileRepairRequired: Bool
    public let profileUnreadable: String?
    public init(
        hasExisting: Bool,
        currentPersonaName: String?,
        abilityOverview: [AbilityOverviewEntry],
        pendingRecovery: Bool = false,
        resetRequired: Bool = false,
        profileRepairRequired: Bool = false,
        profileUnreadable: String? = nil
    ) {
        self.hasExisting = hasExisting
        self.currentPersonaName = currentPersonaName
        self.abilityOverview = abilityOverview
        self.pendingRecovery = pendingRecovery
        self.resetRequired = resetRequired
        self.profileRepairRequired = profileRepairRequired
        self.profileUnreadable = profileUnreadable
    }
}
public struct OnboardingCompletePayload: Sendable, Equatable {
    public let agentName: String
    public let personaType: String
    public let userName: String
    var identity: (agent: String, user: String, personaType: String) {
        (agentName.trimmingCharacters(in: .whitespacesAndNewlines),
         userName.trimmingCharacters(in: .whitespacesAndNewlines),
         personaType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
    public init(agentName: String, personaType: String, userName: String) {
        self.agentName = agentName
        self.personaType = personaType
        self.userName = userName
    }
}
public struct OnboardingCompleteResult: Sendable, Equatable {
    public let ok: Bool
    public let agentName: String?
    public let personaType: String?
    public let userName: String?
    public let error: String?
    public let detail: String?
    public init(
        ok: Bool,
        agentName: String? = nil,
        personaType: String? = nil,
        userName: String? = nil,
        error: String? = nil,
        detail: String? = nil
    ) {
        self.ok = ok
        self.agentName = agentName
        self.personaType = personaType
        self.userName = userName
        self.error = error
        self.detail = detail
    }
}
public struct OnboardingResetResult: Sendable, Equatable {
    public let ok: Bool
    public let error: String?
    public init(
        ok: Bool,
        error: String? = nil
    ) {
        self.ok = ok
        self.error = error
    }
}
public enum OnboardingError: Error, Sendable, Equatable, LocalizedError {
    case ioFailure(String)
    case conflict(String)
    public var errorDescription: String? {
        switch self {
        case .ioFailure(let s): return "io failure: \(s)"
        case .conflict(let s): return s
        }
    }
}
