import Foundation
import NativeAgentShared
import NativeAgentCore
import SenseCore
import MindCore
import PersistenceCore
import MacNerves
import DeskCore
import ProviderRouting
// Blueprint: | `MaintenanceBackgroundWork.swift` | Compose maintenance and settle guarded reclamation |

public struct MaintenanceBackgroundWork: Sendable {
    let port: any MaintenanceBackgroundWorkPort

    public init(port: any MaintenanceBackgroundWorkPort) { self.port = port }

    public func makeDataRootDiskHygieneLoop(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> DataRootDiskHygieneCheck {
        DataRootDiskHygieneCheck(
            dataRoot: dataRoot,
            fileNotice: { report in await fileDiskHygieneNotice(dataRoot: dataRoot, report: report) }
        )
    }

    public let diskHygieneCardId = "disk-hygiene"

    private func diskStorageOwners(dataRoot: URL) -> [DiskStorageOwner] {
        port.diskStorageOwners(dataRoot: dataRoot) + [
            DiskStorageOwner(id: "residue", plan: {
                let roots = DataRootDiskHygiene.residueRelativePrefixes
                var candidates: [String: DiskStorageOwner.Candidate] = [:]
                for path in roots where FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) {
                    candidates[path] = try DiskStorageOwner.candidate(path, dataRoot: dataRoot)
                }
                return DiskStorageOwner.Plan(owner: "residue", roots: roots,
                    policy: "Unused HuggingFace residue moves to Trash.", candidates: candidates)
            }, reclaim: { saved in
                saved.candidates.sorted(by: { $0.key < $1.key }).map { path, token in
                    guard DataRootDiskHygiene.residueRelativePrefixes.contains(path) else {
                        return DiskStorageOwner.Outcome(relativePath: path, skippedReason: "not declared by this owner; kept")
                    }
                    return DiskStorageOwner.trash(path, candidate: token, dataRoot: dataRoot)
                }
            })
        ]
    }

    public func fileDiskHygieneNotice(dataRoot: URL, report: DiskHygieneReport) async -> Bool {
        guard !report.readFailed else {
            nativeLog("Disk hygiene accounting incomplete; prior notice preserved: %@", report.readFailures.joined(separator: "; "))
            return false
        }
        // Bounded accounting remains useful but cannot clear a notice.
        let partial = report.truncated || report.depthTruncated
        guard report.tripped else {
            if partial { return true }
            do {
                try await BodyNotice.resolve(key: diskHygieneCardId, from: "disk_hygiene", dataRoot: dataRoot)
                return true
            } catch {
                nativeLog("Disk hygiene: resolved notice could not be archived: %@", String(describing: error))
                return false
            }
        }
        var plans: [DiskStorageOwner.Plan] = []
        var planReads: [JSONValue] = []
        for owner in diskStorageOwners(dataRoot: dataRoot) {
            do {
                plans.append(try await owner.plan())
                planReads.append(.object(["owner": .string(owner.id), "status": .string("available")]))
            } catch {
                planReads.append(.object(["owner": .string(owner.id), "status": .string("unavailable"),
                                          "error": .string(error.localizedDescription)]))
            }
        }
        var usage = report.storageBytes.filter { !$0.key.contains("/") }
        for plan in plans {
            var bytes: Int64 = 0
            for root in plan.roots {
                let size = report.storageBytes[root] ?? 0
                bytes += size
                let top = String(root.split(separator: "/").first ?? "")
                usage[top, default: 0] -= size
            }
            usage[plan.owner, default: 0] += bytes
        }
        let reclaimable = plans.reduce(Int64(0)) { sum, plan in
            sum + plan.candidates.values.reduce(0) { $0 + $1.sizeBytes }
        }
        let finding = (usage.filter { $0.value > DataRootDiskHygiene.defaultDirectoryThreshold }
            .keys.sorted() + (report.totalOverBudget ? ["dynamic"] : [])
            + report.largeFiles.map { "file:\($0.relativePath)" }.sorted()
            + plans.filter { !$0.candidates.isEmpty }.map { "reclaim:\($0.owner)" }.sorted()
            + ["reclaim-tier:\(reclaimable / DataRootDiskHygiene.defaultDirectoryThreshold)"])
            .joined(separator: "|")
        let usageRows: [JSONValue] = usage.map { owner, bytes in
            let plan = plans.first { $0.owner == owner }
            let reclaim = plan?.candidates.values.reduce(Int64(0)) { $0 + $1.sizeBytes } ?? 0
            return .object(["owner": .string(owner), "bytes": .int(bytes),
                            "size": .string(DataRootDiskHygiene.humanSize(bytes)),
                            "reclaimSize": .string(DataRootDiskHygiene.humanSize(reclaim)),
                            "policy": plan.map { .string($0.policy) } ?? .null])
        }
        var actions: [PartFace.Action] = []
        if reclaimable > 0 { actions.append(.init(id: "act", label: "Clean Up", role: .primary)) }
        actions += [.init(id: "archive", label: "Archive"), .init(id: "dismiss", label: "Dismiss")]
        do {
            let content = try await port.assistanceCard(dataRoot: dataRoot, input: .object([
                "kind": .string("storage"), "usage": .array(usageRows), "planReads": .array(planReads),
                "plans": .array(plans.map { .object(["notes": .array($0.notes.map(JSONValue.string))]) }),
                "reclaimable": .int(reclaimable),
                "dynamicSize": .string(DataRootDiskHygiene.humanSize(report.dynamicBytes)),
                "budgetSize": .string(DataRootDiskHygiene.humanSize(DataRootDiskHygiene.defaultTotalThreshold)),
                "modelSize": .string(DataRootDiskHygiene.humanSize(report.staticModelBytes)),
                "reclaimSize": .string(DataRootDiskHygiene.humanSize(reclaimable)),
                "accounting": .object(["status": .string(report.truncated || report.depthTruncated || report.readFailed ? "partial" : "available"),
                    "truncated": .bool(report.truncated), "depthTruncated": .bool(report.depthTruncated), "readFailed": .bool(report.readFailed)])
            ]))
            let forPerson = ForPerson.at(dataRoot)
            let latest = try await forPerson.matters().first { $0.face?.from == "disk_hygiene" }
            if let latest, latest.face?.row?.tone == .done {
                guard let at = NativeTimestampFormat.parseISO8601FractionalFirst(latest.updatedAt ?? latest.at) else {
                    throw diskFailure(409, "The cleanup receipt has no readable time; a later scan cannot be established.")
                }
                if at > report.startedAt {
                    throw diskFailure(409, "Disk cleanup completed after this scan; fresh accounting is required.")
                }
            }
            var episodeFinding = finding
            if let latest, latest.progress != "resolved", latest.outcome?.domain != "disk_hygiene" {
                let saved = try readDiskOffer(latest)
                let old = try diskFinding(saved.finding)
                let new = try diskFinding(finding)
                if new.keys.isSubset(of: old.keys), new.tier <= old.tier { episodeFinding = saved.finding }
            }
            let findingID = episodeFinding
            let offer = DiskCleanupOffer(finding: episodeFinding, plans: plans)
            let choices = actions
            try await BodyNotice.tell(key: diskHygieneCardId, from: "disk_hygiene",
                finding: findingID, dataRoot: dataRoot) { id in
                if let cleaned = try await forPerson.matters().first(where: {
                    $0.face?.from == "disk_hygiene" && $0.face?.row?.tone == .done
                }) {
                    guard let at = NativeTimestampFormat.parseISO8601FractionalFirst(cleaned.updatedAt ?? cleaned.at) else {
                        throw diskFailure(409, "The cleanup receipt time is unreadable; the scan's order is unknown.")
                    }
                    if at > report.startedAt { throw diskFailure(409, "Cleanup completed after this scan; fresh accounting is required.") }
                }
                if let current = try await forPerson.matter(id),
                   ForPerson.reading(current) == .archived || ForPerson.reading(current) == .dismissed { return }
                let path = dataRoot.appendingPathComponent("disk/cleanup/" + id + ".json")
                try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try await SwiftNativePersistenceCore.withFileLock(path) {
                    if let current = try await forPerson.matter(id),
                       current.face?.row?.tone == .done || current.outcome?.domain == "disk_hygiene" {
                        throw diskFailure(409, "Disk cleanup settled this offer; fresh accounting is required.")
                    }
                    try JSONEncoder().encode(offer).write(to: path, options: .atomic)
                    try await port.tell(Matter(id: id, form: reclaimable > 0 ? .ask : .words, from: "disk_hygiene",
                        title: content.title, summary: content.summary, words: content.detail, choices: choices,
                        artifacts: [.init(source: Matter.files, id: path.path)]),
                        dataRoot: dataRoot, reach: reclaimable > 0 ? .person(from: nil) : .inbox, turn: nil)
                }
            }
            return true
        } catch {
            nativeLog("Disk hygiene: plan could not be saved: %@", String(describing: error))
            return false
        }
    }

    private struct DiskCleanupOffer: Codable, Sendable {
        let finding: String
        let plans: [DiskStorageOwner.Plan]
    }

    private func diskFinding(_ finding: String) throws -> (keys: Set<String>, tier: Int64) {
        let parts = finding.split(separator: "|").map(String.init)
        let tiers = parts.filter { $0.hasPrefix("reclaim-tier:") }
        guard tiers.count == 1, let tier = Int64(tiers[0].dropFirst("reclaim-tier:".count)), tier >= 0 else {
            throw diskFailure(409, "The saved disk finding is unreadable; no cleanup scope was inferred.")
        }
        return (Set(parts.filter { !$0.hasPrefix("reclaim-tier:") }), tier)
    }

    private func diskFailure(_ code: Int, _ words: String) -> NSError {
        NSError(domain: "NativeAgentDisk", code: code, userInfo: [NSLocalizedDescriptionKey: words])
    }

    private func diskOfferPath(_ matter: Experience) throws -> URL {
        guard let path = matter.face?.artifacts.first(where: { $0.source == Matter.files })?.id else {
            throw diskFailure(409, "No saved cleanup offer. Refresh the disk finding before cleaning up.")
        }
        return URL(fileURLWithPath: path)
    }

    private func readDiskOffer(_ matter: Experience) throws -> DiskCleanupOffer {
        try JSONDecoder().decode(DiskCleanupOffer.self, from: Data(contentsOf: diskOfferPath(matter)))
    }

    /// Clean Up runs exactly the disk owner's saved offer; it never scans or expands its scope.
    public func cleanUpDiskHygiene(dataRoot: URL = PersistenceCore.defaultDataRoot(), matterID: String? = nil) async throws -> String {
        let forPerson = ForPerson.at(dataRoot)
        let selected: Experience?
        if let matterID { selected = try await forPerson.matter(matterID) }
        else { selected = try await forPerson.matters().first { $0.face?.from == "disk_hygiene" } }
        guard let selected, selected.face?.from == "disk_hygiene" else {
            throw diskFailure(409, "No saved cleanup offer. Refresh the disk finding before cleaning up.")
        }
        let path = try diskOfferPath(selected)
        return try await SwiftNativePersistenceCore.withFileLock(path) {
            guard let current = try await forPerson.matter(selected.id),
                  ForPerson.reading(current) == .unread || ForPerson.reading(current) == .read,
                  current.face?.row?.tone == .attention else {
                throw diskFailure(409, "This cleanup offer is already settled; no files were moved.")
            }
            let offer = try readDiskOffer(current)
            guard offer.plans.contains(where: { !$0.candidates.isEmpty }) else {
                throw diskFailure(409, "No safely reclaimable bytes are offered. Storage was kept.")
            }
            let owners = diskStorageOwners(dataRoot: dataRoot)
            var outcomes: [DiskStorageOwner.Outcome] = []
            for plan in offer.plans where !plan.candidates.isEmpty {
                do {
                    guard let owner = owners.first(where: { $0.id == plan.owner }) else {
                        throw diskFailure(409, "Storage owner is unavailable; kept.")
                    }
                    outcomes += try await owner.reclaim(plan)
                } catch {
                    outcomes += plan.candidates.keys.sorted().map {
                        DiskStorageOwner.Outcome(relativePath: $0, skippedReason: error.localizedDescription)
                    }
                }
            }
            let reclaimed = outcomes.filter { $0.skippedReason == nil }.reduce(Int64(0)) { $0 + $1.sizeBytes }
            let skipped = outcomes.filter { $0.skippedReason != nil }.count
            let summary = "Reclaimed \(DataRootDiskHygiene.humanSize(reclaimed)) from app storage to Trash; \(skipped) skipped."
            let receipt = summary + "\n" + outcomes.map {
                if let reason = $0.skippedReason { return "• Skipped \($0.relativePath): \(reason)" }
                return "• Moved \($0.relativePath) to Trash: \(DataRootDiskHygiene.humanSize($0.sizeBytes))"
            }.joined(separator: "\n") + "\nTrash is recoverable and still occupies disk space until you empty it."
            let result: Result<Void, Error> = await settle {
                do {
                    try await forPerson.tell(Matter(id: current.id, form: .done, from: "disk_hygiene",
                        title: "Disk cleanup", summary: summary, words: receipt,
                        artifacts: [.init(source: Matter.files, id: path.path)]), doors: [])
                    try await forPerson.answered(current.id, evidence: .init(source: Matter.files, id: path.path))
                    try await forPerson.putAway(current.id, .resolved)
                    return .success(())
                } catch { return .failure(error) }
            }
            do { try result.get() }
            catch { throw diskFailure(500, receipt + "\nCleanup completed, but its receipt could not be saved: " + error.localizedDescription) }
            if reclaimed == 0, skipped > 0 { throw diskFailure(409, receipt) }
            return summary
        }
    }

}
