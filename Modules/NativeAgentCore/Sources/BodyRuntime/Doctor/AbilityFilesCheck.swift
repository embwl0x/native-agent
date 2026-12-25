import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AbilityFilesCheck.swift` | Check ability and bundled seed integrity |

public struct AbilityFilesCheck: DoctorCheck {
    static let checkID = "ability_files"
    public let id = Self.checkID
    public let title = "Ability Files"
    private let root: URL
    private struct SeedInstallation: Sendable {
        let failures: [String]
        let current: Int
        let prepared: Int
    }
    nonisolated(unsafe) private static var seedInstallations: [String: SeedInstallation] = [:]

    package static func recordSeedInstallation(failures: [String], current: Int, prepared: Int, root: URL) {
        AbilityStore.withLock {
            unsafe seedInstallations[root.standardizedFileURL.path] = SeedInstallation(failures: failures, current: current, prepared: prepared)
        }
        NotificationCenter.default.post(name: AbilityStore.lastRunDidChange, object: nil)
    }

    static func seedFailures(_ root: URL) -> [String] {
        AbilityStore.withLock { unsafe seedInstallations[root.standardizedFileURL.path]?.failures ?? [] }
    }

    public init(root: URL = defaultDataRoot()) { self.root = root }

    public func run() async -> CheckResult {
        let installation = AbilityStore.withLock { unsafe Self.seedInstallations[root.standardizedFileURL.path] }
        if let failures = installation?.failures, !failures.isEmpty {
            let seeds = failures.compactMap { failure in
                failure.range(of: ": ").map { String(failure[..<$0.lowerBound]) }
            }
            return CheckResult(source: "abilities/", id: id, title: title, status: "fail",
                detail: "Bundled seed installation has \(failures.count) failure(s): "
                    + (seeds.isEmpty ? "the bundled ability directory could not be read" : seeds.joined(separator: ", ")) + ".",
                harm: "Bundled parts could not be installed; their capabilities are unavailable.",
                human_action: """
                    Tell the user: NativeAgent could not install the named bundled parts; preserve existing parts and the reported \
                    installation errors.
                    """, owner: .builder)
        }
        do {
            let inventory = try AbilityStore(dataRoot: root).inventory()
            if let first = inventory.damaged.first?.failure {
                return CheckResult(source: first.owner, nextCall: first.nextCall, id: id, title: title, status: "fail",
                    detail: inventory.damaged.map { $0.failure.localizedDescription }.joined(separator: " ")
                        + " \(inventory.files.count) other ability files read successfully.",
                    harm: "The named abilities cannot load; every other ability is unaffected.",
                    human_action: first.tap ?? first.instruction, ask: first.personDecides ? .permission : nil)
            }
            let files = inventory.files
            let seeds = installation.map {
                " Bundled seeds this launch: \($0.current) current (admission skipped), \($0.prepared) admissions prepared."
            } ?? " Bundled seed installation has not been observed this launch."
            return CheckResult(source: "abilities/", id: id, title: title, status: "ok", detail: "\(files.count) ability files read successfully." + seeds)
        } catch {
            let failure = (error as? ToolFailureError).flatMap { $0.owner == nil ? nil : $0 }
                ?? AbilityStore(dataRoot: root).repairFailure(source: root.appendingPathComponent("abilities"), detail: error.localizedDescription)
            return CheckResult(source: failure.owner, nextCall: failure.nextCall,
                id: id, title: title, status: "fail", detail: error.localizedDescription,
                harm: "The affected ability cannot load. A failed migration leaves all original stores untouched.",
                human_action: failure.tap ?? failure.instruction, ask: failure.personDecides ? .permission : nil)
        }
    }
}
