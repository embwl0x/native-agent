import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `DoctorReadings.swift` | Checked findings and recovery; explicit human_action; CheckResult report/experience projection |

public struct CheckResult: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var status: String
    public var detail: String
    public var harm: String?
    public var repair: String?
    public var receipt: String?
    public var repairApplied: Bool?
    public var human_action: String?
    public var repair_available: Bool?
    public var automaticRepairEligible: Bool?
    public var ask: DoctorAskKind?
    public var owner: DoctorOwner?
    public var source: String?
    public var nextCall: String?
    public var repairExperience: Experience?

    public init(
        source: String? = nil,
        nextCall: String? = nil,
        id: String,
        title: String,
        status: String,
        detail: String,
        harm: String? = nil,
        repair: String? = nil,
        receipt: String? = nil,
        repairApplied: Bool? = nil,
        human_action: String? = nil,
        repair_available: Bool? = nil,
        automaticRepairEligible: Bool? = nil,
        ask: DoctorAskKind? = nil,
        owner: DoctorOwner? = nil,
        repairExperience: Experience? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.detail = detail
        self.harm = harm
        self.repair = repair
        self.receipt = receipt
        self.repairApplied = repairApplied
        self.human_action = human_action
        self.repair_available = repair_available
        self.automaticRepairEligible = automaticRepairEligible
        self.ask = ask
        self.owner = owner
        self.source = source
        self.nextCall = nextCall
        self.repairExperience = repairExperience
    }

    public func recoveryAction() -> String? {
        if let action = human_action?.trimmingCharacters(in: .whitespacesAndNewlines), !action.isEmpty {
            return action
        }
        return nil
    }
}

extension CheckResult {
    public var checkID: String {
        if let domain = repairExperience?.outcome?.domain, domain.hasPrefix("doctor.check:") { return String(domain.dropFirst("doctor.check:".count)) }
        return id
    }

    public var repairOwner: String? {
        if let repairExperience { return RepairDebt(repairExperience).readout(repairExperience).owner }
        return owner == .builder ? "NativeAgent code: " + checkID : source
    }

    public var repairCall: String? {
        if let repairExperience { return nextCall ?? RepairDebt(repairExperience).readout(repairExperience).nextCall?.recorded }
        guard DoctorSafeRepairPolicy.isAdverse(status), ask == nil else { return nil }
        if let nextCall { return nextCall }
        if repair_available == true {
            return ToolFailureError.call("app", ["action": .string("doctor.repair"), "args": .object(["check_id": .string(id)])])
        }
        return nil
    }

    public var repairTap: String? {
        if repairExperience != nil { return human_action }
        guard DoctorSafeRepairPolicy.isAdverse(status), ask != nil || repairCall == nil else { return nil }
        if owner == .builder {
            return "Ask the user to resolve \(repairOwner ?? checkID). " + (recoveryAction()
                ?? """
                    Report this app defect and failed check \(checkID) to NativeAgent's maintainer; preserve saved data and all Trust, sign-in \
                    and privacy decisions.
                    """)
        }
        return recoveryAction()
    }

    public var remedy: JSONValue? {
        guard repairExperience != nil || DoctorSafeRepairPolicy.isAdverse(status), let repairOwner else { return nil }
        let repairTap = self.repairTap
        if ask != nil { return repairTap.map { Repair.why(owner: repairOwner, tap: $0) } }
        let call = if let nextCall { RepairDebt.readCall(nextCall) }
            else if let repairExperience { RepairDebt(repairExperience).readout(repairExperience).nextCall }
            else { repairCall.map(RepairDebt.readCall) }
        guard call != nil || repairTap != nil else { return nil }
        let instruction: String? = if let call, call.value == nil {
            call.words
        } else if repair_available == true {
            "Press Repair in Diagnostics → Health checks to retry this check."
        } else {
            call == nil ? repairTap : repair ?? human_action ?? "Use the native repair action for \(repairOwner), preserving the original bytes."
        }
        return Repair.remedy(owner: repairOwner, nextCall: call?.value, tap: repairTap, instruction: instruction)
    }

    public var repairFace: String {
        detail
    }

    public func settled(liveAvailable: Bool, coreAvailable: Bool) -> CheckResult {
        let humanAction = recoveryAction() ?? (liveAvailable
            ? "Press Repair in Diagnostics → Health checks to retry this live service."
            : nil)
        var reading = self
        reading.repair = liveAvailable ? "Press Repair in Diagnostics → Health checks to retry this live service." : (coreAvailable ? repair : nil)
        reading.human_action = humanAction
        reading.repair_available = liveAvailable || coreAvailable
        reading.owner = DoctorOwner.of(self, repairAvailable: liveAvailable || coreAvailable)
        return reading
    }
}

public enum DoctorAskKind: String, Sendable, Codable, Equatable {
    case signIn = "sign_in"
    case permission
}

public enum DoctorOwner: String, Sendable, Codable, Equatable {
    case app, owner, agent, builder

    public static func of(_ row: CheckResult, repairAvailable: Bool) -> DoctorOwner? {
        guard DoctorSafeRepairPolicy.isAdverse(row.status) else { return nil }
        if repairAvailable { return .app }
        if row.ask != nil { return .owner }
        guard let harm = row.harm?.trimmingCharacters(in: .whitespacesAndNewlines), !harm.isEmpty else { return nil }
        return row.owner == .builder ? .builder : .agent
    }
}

public enum DoctorChecksError: Error, LocalizedError {
    case underlying(String)

    public var errorDescription: String? {
        switch self {
        case .underlying(let m): return m
        }
    }
}

public typealias DoctorTelegramSnapshot = (
    enabled: Bool,
    tokenConfigured: Bool,
    isTransientPollInterruption: Bool,
    actionableError: String?,
    pollerEnabled: Bool,
    hasFreshSuccessfulPoll: Bool,
    isStarting: Bool
)
public typealias DoctorAutonomySnapshot = (enabled: Bool?, disabledReason: String?, status: String, mode: String?)
public typealias DoctorToolSnapshot = (status: String, name: String)
public typealias DoctorBridgeSnapshot = (name: String, health: (failure: String?, boundPort: UInt16?, isActive: Bool, port: UInt16), expected: Bool)

public struct DoctorExecutableRepair: Sendable {
    public let checkID: String
    public let run: @Sendable () async throws -> DoctorRepairAttempt

    public init(checkID: String, run: @escaping @Sendable () async throws -> DoctorRepairAttempt) {
        self.checkID = checkID
        self.run = run
    }
}

public enum DoctorRepairAttempt: Sendable {
    case completed(String)
    case unverified(String)

    public var detail: String {
        switch self {
        case .completed(let detail), .unverified(let detail): return detail
        }
    }

    public var completed: Bool {
        if case .completed = self { return true }
        return false
    }
}

public enum DoctorProviderRuntimeReading: Sendable {
    case healthy(DoctorProviderProbeReading)
    case unhealthy(String)
    case configurationIssue(CheckResult)
    case unavailable
}
public enum DoctorProviderProbeReading: Sendable {
    case current
    case stale(String?)
    case unavailable(String)
    case failed(String)
}
