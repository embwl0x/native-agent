import Foundation
import PersistenceCore
// Blueprint: | `DoctorChecks.swift` | Run storage first, then the others together, preserving inventory order across concurrent checks |

public protocol DoctorCheck: Sendable {
    var id: String { get }
    var title: String { get }
    func run() async -> CheckResult
}

public protocol RepairingDoctorCheck: DoctorCheck {
    func run(repair: Bool) async -> CheckResult
}

public protocol TurnEvidenceDoctorCheck: DoctorCheck {
    func run(fresh: Bool) async -> CheckResult
}

public extension TurnEvidenceDoctorCheck {
    func run() async -> CheckResult { await run(fresh: false) }
}

public extension RepairingDoctorCheck {
    func run() async -> CheckResult {
        await run(repair: false)
    }
}

public actor DoctorChecks: Sendable {
    private let checks: [DoctorCheck]
    private let freshMeasurement: Bool

    public static let defaultChecks: [DoctorCheck] = checks()

    public static func checks(root: URL? = nil) -> [DoctorCheck] {
        let dataRoot = root ?? defaultDataRoot()
        return [
            StorageCheck(root: dataRoot),
            RuntimeJSONStoresCheck(root: dataRoot),
            AbilityFilesCheck(root: dataRoot),
            RunLedgerIntegrityCheck(root: dataRoot),
            ChatSessionsCheck(root: dataRoot),
            SessionIdentityCheck(root: dataRoot),
            PromptPrefixHealthCheck(root: dataRoot),
            SubconsciousVitalsCheck(root: dataRoot),
            ModelCompensationsCheck(root: dataRoot),
            ChatMessagesIntegrityCheck(root: dataRoot),
            PersonaEngineCheck(root: root),
            MemoryStoreCheck(root: dataRoot),
            CoreMLEmbedderCheck(root: dataRoot),
            ICloudBridgeStateCheck(dataRoot: dataRoot),
            OpLogHealthCheck(root: dataRoot),
            OAuthTokenExpiryCheck(root: dataRoot),
        ]
    }

    public init(checks: [DoctorCheck] = DoctorChecks.defaultChecks, freshMeasurement: Bool = false) {
        self.checks = checks
        self.freshMeasurement = freshMeasurement
    }

    public func runAll() async -> [CheckResult] { await run(onlyTurnEvidence: false) }

    func run(onlyTurnEvidence: Bool) async -> [CheckResult] {
        let fresh = onlyTurnEvidence || freshMeasurement
        var sequentialResults: [(Int, CheckResult)] = []
        var concurrentChecks: [(Int, any DoctorCheck)] = []
        for (index, check) in checks.enumerated() {
            if onlyTurnEvidence && !(check is any TurnEvidenceDoctorCheck) { continue }
            if check is StorageCheck {
                sequentialResults.append((index, await check.run()))
            } else {
                concurrentChecks.append((index, check))
            }
        }
        let ordered = await withTaskGroup(of: (Int, CheckResult).self) { group in
            for (index, check) in concurrentChecks {
                group.addTask {
                    if fresh, let turn = check as? any TurnEvidenceDoctorCheck {
                        return (index, await turn.run(fresh: true))
                    }
                    return (index, await check.run())
                }
            }
            var collected = sequentialResults
            collected.reserveCapacity(checks.count)
            for await item in group { collected.append(item) }
            return collected
        }
        return ordered.sorted { $0.0 < $1.0 }.map(\.1)
    }

    public func runCheck(id: String, repair: Bool, scope: DoctorRepairScope) async -> CheckResult? {
        for check in checks where check.id == id {
            if let repairable = check as? any RepairingDoctorCheck {
                return await repairable.run(repair: repair && DoctorSafeRepairPolicy.allowsCoreRepair(id, scope: scope))
            }
            return await check.run()
        }
        return nil
    }
}

public func makeDoctorChecks(root: URL? = nil, freshMeasurement: Bool = false) -> DoctorChecks {
    let root = root == defaultDataRoot() ? nil : root
    let checks = root.map { DoctorChecks.checks(root: $0) } ?? DoctorChecks.defaultChecks
    return DoctorChecks(checks: checks, freshMeasurement: freshMeasurement)
}
