import Foundation
import PersistenceCore
// Blueprint: | `DoctorChecks.swift` | Ordered Doctor inventory; StorageCheck-first setup; concurrent readings and scoped repair |

public protocol DoctorCheck: Sendable {
    var id: String { get }
    var title: String { get }
    func run() async -> CheckResult
}

public protocol RepairingDoctorCheck: DoctorCheck {
    func run(repair: Bool) async -> CheckResult
}

public extension RepairingDoctorCheck {
    func run() async -> CheckResult {
        await run(repair: false)
    }
}

public actor DoctorChecks: Sendable {
    private let checks: [DoctorCheck]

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

    public init(checks: [DoctorCheck] = DoctorChecks.defaultChecks) {
        self.checks = checks
    }

    public func runAll() async -> [CheckResult] {
        var sequentialResults: [(Int, CheckResult)] = []
        var concurrentChecks: [(Int, any DoctorCheck)] = []
        for (index, check) in checks.enumerated() {
            if check is StorageCheck {
                sequentialResults.append((index, await check.run()))
            } else {
                concurrentChecks.append((index, check))
            }
        }
        let ordered = await withTaskGroup(of: (Int, CheckResult).self) { group in
            for (index, check) in concurrentChecks {
                group.addTask {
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
    var checks = root.map { DoctorChecks.checks(root: $0) } ?? DoctorChecks.defaultChecks
    if freshMeasurement {
        checks = checks.map { check in
            switch check.id {
            case "prompt_prefix_health": PromptPrefixHealthCheck(root: root ?? defaultDataRoot(), cacheTTL: 0)
            case "subconscious_vitals": SubconsciousVitalsCheck(root: root ?? defaultDataRoot(), cacheTTL: 0)
            case "model.shims": ModelCompensationsCheck(root: root ?? defaultDataRoot(), cacheTTL: 0)
            default: check
            }
        }
    }
    return DoctorChecks(checks: checks)
}
