import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `DoctorReadings.swift` | Checked findings and recovery; explicit human_action; a failed check's remedy |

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
    public var canRepairAttachment: Bool?
    public var affectedAccounts: [String]?
    public var ask: DoctorAskKind?
    public var owner: DoctorOwner?
    public var source: String?
    public var nextCall: String?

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
        canRepairAttachment: Bool? = nil,
        affectedAccounts: [String]? = nil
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
        self.canRepairAttachment = canRepairAttachment
        self.affectedAccounts = affectedAccounts
        self.ask = ask
        self.owner = owner
        self.source = source
        self.nextCall = nextCall
    }

    func carryingReceipt(from previous: CheckResult?) -> CheckResult {
        guard let previous, previous.repairApplied != nil else { return self }
        var current = self
        current.receipt = previous.receipt
        current.repairApplied = previous.repairApplied
        return current
    }

    public static func unread(source: String, id: String, title: String, detail: String,
                              recovery: String = "Press Run checks in Diagnostics to read it again.") -> CheckResult {
        CheckResult(source: source, id: id, title: title, status: "unread", detail: detail, human_action: recovery)
    }

    public func recoveryAction() -> String? {
        if let action = human_action?.trimmingCharacters(in: .whitespacesAndNewlines), !action.isEmpty {
            return action
        }
        return nil
    }
}

extension CheckResult {
    public var repairOwner: String? { owner == .builder ? "NativeAgent code: " + id : source }

    public var remedy: JSONValue? {
        guard DoctorSafeRepairPolicy.isAdverse(status), let repairOwner else { return nil }
        let check = JSONValue.object(["action": .string("doctor.repair"), "args": .object(["check_id": .string(id)])])
        let call = ask != nil ? nil : Repair.call(nextCall)
            ?? (repair_available == true ? .object(["tool": .string("app"), "input": check]) : nil)
        if let call {
            return Repair.remedy(owner: repairOwner, nextCall: call, tap: nil, instruction: repair_available == true
                ? "Press Repair in Diagnostics → Checks to retry this check."
                : repair ?? human_action ?? "Use the native repair action for \(repairOwner), preserving the original bytes.")
        }
        let tap = owner != .builder ? recoveryAction() : "Ask the user to resolve \(repairOwner). " + (recoveryAction()
            ?? """
                Report this app defect and failed check \(id) to NativeAgent's maintainer; preserve saved data and all Trust, sign-in \
                and privacy decisions.
                """)
        return tap.map { ask != nil ? Repair.why(owner: repairOwner, tap: $0)
            : Repair.remedy(owner: repairOwner, nextCall: nil, tap: $0, instruction: $0) }
    }

    public func settled(liveAvailable: Bool, coreAvailable: Bool) -> CheckResult {
        let humanAction = recoveryAction() ?? (liveAvailable
            ? "Press Repair in Diagnostics → Checks to retry this live service."
            : nil)
        var reading = self
        reading.repair = liveAvailable ? "Press Repair in Diagnostics → Checks to retry this live service." : (coreAvailable ? repair : nil)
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
