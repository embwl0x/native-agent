import CoreFoundation
import Foundation
import Security
import CloudKit
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ICloudBridgeStateCheck.swift` | CloudKit and local sync verdicts; signed evidence stays with its owner |

public struct ICloudBridgeStateCheck: RepairingDoctorCheck {
    public let id: String = "icloud_bridge_state"
    public let title: String = "iCloud Bridge State"
    private let dataRoot: URL

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot
    }

    static func localSyncStateWarnings(dataRoot: URL) -> (details: [String], fault: Bool, pending: [String]) {
        var warnings: [String] = []
        var pending: [String] = []
        var localFault = false
        let stranded: [String]
        do { stranded = try ICloudSyncStatePaths.completedUnarchivedMsgIds(dataRoot: dataRoot) }
        catch {
            return (["""
                Completed-command replay evidence is unavailable: \(error.localizedDescription). Restore access to the completion-marker \
                directory; command admission stays paused.
                """], true, [])
        }
        if !stranded.isEmpty {
            warnings.append(
                "\(stranded.count) iPhone command(s) completed but their completion record could not be filed "
                + """
                    with local markers at \
                    \(stranded.prefix(3).map { ICloudSyncStatePaths.completedUnarchivedMarker(dataRoot: dataRoot, msgId: $0).path }.joined(separator: ", "))
                    """
                + "\(stranded.count > 3 ? ", …" : ""); they remain marked completed"
            )
        }
        let skipsURL = ICloudSyncStatePaths.snapshotSkips(dataRoot: dataRoot)
        do {
            let skips = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: skipsURL))
            let superseded = DeviceSyncError.supersededStatusWrite.localizedDescription
            let groups = skips.keys.sorted().filter { group in
                guard !group.hasPrefix("_"), let reason = skips[group] else { return false }
                if reason.hasPrefix("publish failed ("), let separator = reason.range(of: "): "),
                   reason[separator.upperBound...] == superseded {
                    pending.append(group)
                    return false
                }
                return true
            }
            if !groups.isEmpty {
                let byReason = Dictionary(grouping: groups) { String(skips[$0, default: ""].prefix(160)) }
                warnings.append(
                    "iPhone is showing stale \(groups.joined(separator: ", ")) — the last snapshot pass could not "
                    + "build or publish \(groups.count == 1 ? "that group" : "those groups"): "
                    + byReason.keys.sorted().map { "\(byReason[$0, default: []].joined(separator: ", ")) (\($0))" }
                        .joined(separator: "; ")
                )
            }
        } catch CocoaError.fileReadNoSuchFile {
        } catch {
            localFault = true
            warnings.append("""
                iPhone snapshot skip history is unavailable at \(skipsURL.path): \(error.localizedDescription). Repair this ledger before \
                treating phone snapshots as current
                """)
        }
        return (warnings, localFault || !stranded.isEmpty, pending)
    }

    private func merging(_ result: CheckResult) -> CheckResult {
        let local = Self.localSyncStateWarnings(dataRoot: dataRoot)
        let warnings = local.details
        let corrupt = ICloudSyncStatePaths.processedIdsCorruptBackup(dataRoot: dataRoot)
        let history = FileManager.default.fileExists(atPath: corrupt.path)
            ? """
                the processed-command list was unreadable and was preserved as processed_ids.corrupt.json, so iPhone commands from before \
                that point may be re-run
                """ : ""
        guard !warnings.isEmpty || !history.isEmpty || !local.pending.isEmpty else { return result }
        var reading = result
        if !warnings.isEmpty || !history.isEmpty {
            reading.status = result.status == "fail" || local.fault ? "fail" : "warn"
        } else if result.status == "ok" {
            reading.status = "unmeasured"
        }
        let pending = local.pending.isEmpty ? [] : ["A newer write superseded publication for \(local.pending.joined(separator: ", ")); delivery is unconfirmed"]
        reading.detail = ([result.detail.trimmingCharacters(
            in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines))] + warnings + pending + (history.isEmpty ? [] : [history])).joined(separator: "; ") + "."
        return reading
    }

    private static func entitlementValues(_ key: String) -> [String] {
        guard let task = SecTaskCreateFromSelf(nil),
              let raw = SecTaskCopyValueForEntitlement(task, key as CFString, nil) else { return [] }
        if let values = raw as? [String] { return values }
        if let value = raw as? String { return [value] }
        return []
    }

    public func run(repair: Bool) async -> CheckResult {
        let containerID: String
        do { containerID = try NativeAgentICloudBridgeConstants.containerID }
        catch {
            return merging(CheckResult(source: "iCloud build configuration", id: id, title: title,
                status: "fail", detail: error.localizedDescription, owner: .builder))
        }
        let services = Self.entitlementValues(DeviceCloudKitPreflight.iCloudServicesEntitlementKey)
        guard let snapshot = await ICloudBridgeHealthReader.snapshot(dataRoot: dataRoot) else {
            return merging(CheckResult(source: "iCloud container " + containerID,
                id: id, title: title, status: "unmeasured",
                detail: "iCloud transport health is unmeasured; the app's bridge has not started."
            ))
        }
        // A container not granted by the build's signature cannot use CloudKit; report that mismatch directly.
        let grantedContainers = Self.entitlementValues(DeviceCloudKitPreflight.iCloudContainersEntitlementKey)
        if services.contains("CloudKit"), !grantedContainers.isEmpty, !grantedContainers.contains(containerID) {
            return merging(CheckResult(source: "iCloud container " + containerID,
                id: id, title: title, status: "warn",
                detail: """
                    This build is configured for iCloud container \(containerID), but its signature grants \
                    \(grantedContainers.joined(separator: ", ")), so it has no CloudKit transport for the phone.
                    """,
                harm: "The phone cannot exchange messages with the agent through iCloud.",
                owner: .builder
            ))
        }
        guard services.contains("CloudKit"), grantedContainers.contains(containerID) else {
            return merging(CheckResult(source: "iCloud container " + containerID,
                id: id, title: title, status: "warn",
                detail: "CloudKit lacks its signed service or container entitlement.",
                harm: "The phone cannot exchange messages with the agent through iCloud.",
                owner: .builder
            ))
        }
        return merging(cloudKitResult(snapshot, containerID: containerID))
    }

    private func cloudKitResult(_ snapshot: ICloudBridgeHealthSnapshot, containerID: String) -> CheckResult {
        let neverPaired = snapshot.pairedPhones == 0
        let receive = cloudKitResult(snapshot.health, operation: "receive", containerID: containerID, neverPaired: neverPaired)
        let failures = snapshot.sendFailures.sorted { $0.key < $1.key }.map {
            cloudKitResult($0.value, operation: "send (\($0.key))", containerID: containerID, neverPaired: neverPaired)
        }
        // No iCloud account and no phone ever paired here: phone sync was never set up, so it is off, not a fault.
        if receive.status == "off", !([receive] + failures).contains(where: { DoctorSafeRepairPolicy.isAdverse($0.status) }) {
            return Self.phoneSyncOff(containerID: containerID, id: id, title: title)
        }
        let send = failures.isEmpty
            ? (snapshot.sendMeasured ? "CloudKit has accepted outbound delivery; iOS receipt is not confirmed"
                                     : "CloudKit send health is unmeasured")
            : failures.map { $0.detail.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines)) }.joined(separator: "; ")
        let adverse = ([receive] + failures).first { $0.status == "fail" }
            ?? ([receive] + failures).first { DoctorSafeRepairPolicy.isAdverse($0.status) }
        return CheckResult(source: "iCloud container " + containerID,
            id: id, title: title,
            status: adverse?.status ?? (receive.status == "ok" && snapshot.sendMeasured && failures.isEmpty ? "ok" : "unmeasured"),
            detail: receive.detail.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines)) + "; " + send + ".",
            harm: adverse?.harm, repair: adverse?.repair,
            human_action: adverse?.human_action, ask: adverse?.ask, owner: adverse?.owner
        )
    }

    private static func phoneSyncOff(containerID: String, id: String, title: String) -> CheckResult {
        CheckResult(source: "iCloud container " + containerID, id: id, title: title, status: "off",
                    detail: "Phone sync is off: this Mac is not signed in to iCloud.",
                    human_action: "Sign in to iCloud in System Settings → Apple Account, then pair your iPhone in Connectors → iPhone.")
    }

    private func cloudKitResult(_ health: ICloudBridgeHealthSnapshot.Health, operation: String, containerID: String,
                                neverPaired: Bool) -> CheckResult {
        var status = "warn"
        let detail: String
        var action: String?
        var ask: DoctorAskKind?
        var owner: DoctorOwner?
        switch health {
        case .unmeasured:
            status = "unmeasured"
            detail = "CloudKit \(operation) health is unmeasured; iCloud Drive is not required."
        case .available:
            status = "ok"
            detail = "CloudKit is active and its last \(operation) completed successfully; iCloud Drive is not required."
        case .signedOut:
            detail = "CloudKit \(operation) has no authenticated iCloud account."
            action = "Open System Settings → Apple Account and sign in to iCloud."
            if neverPaired { status = "off" } else { ask = .signIn }
        case .notEntitled:
            owner = .builder
            detail = "CloudKit \(operation) is not configured with its required entitlements."
            action = "Install a signed NativeAgent build granting CloudKit and container \(containerID)."
        case .quotaExceeded:
            detail = "The active CloudKit transport cannot \(operation) because iCloud storage is full."
            action = "Open System Settings → Apple Account → iCloud → Manage and free iCloud storage."
            ask = .permission
        case .accountFailure(let code, let reason):
            detail = "CloudKit \(operation) was rejected: \(reason)"
            switch CKError.Code(rawValue: code) {
            case .notAuthenticated:
                action = "Open System Settings → Apple Account and complete iCloud sign-in."
                if neverPaired { status = "off" } else { ask = .signIn }
            case .missingEntitlement:
                owner = .builder
                action = "Install a signed NativeAgent build granting CloudKit and container \(containerID)."
            case .managedAccountRestricted:
                action = "Ask your Apple Account administrator to allow CloudKit for NativeAgent."
                ask = .permission
            default: status = "fail"
            }
        case .unavailable(let reason):
            status = "fail"
            detail = "The active CloudKit transport's last \(operation) failed: \(reason)"
        case .pairedElsewhere:
            // The phone follows one chosen Mac; a different selection is no fault.
            status = "ok"
            detail = "The iPhone is paired with another Mac (or an earlier install) on this Apple Account; this Mac stays quiet toward it."
            action = "Choose Use my iPhone with this Mac in Connectors → iPhone to disconnect it from the other Mac and connect it here."
        }
        return CheckResult(source: "iCloud container " + containerID + ": " + operation, id: id, title: title, status: status, detail: detail,
                           harm: DoctorSafeRepairPolicy.isAdverse(status) ? "The phone cannot exchange messages with the agent through iCloud." : nil,
                           human_action: action, ask: ask, owner: owner)
    }
}
