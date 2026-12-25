import Foundation
import NativeAgentShared
import Observation
import PersistenceCore
import DeskCore
import MacNerves
import NativeAgentCore
import SenseCore
// Blueprint: | `TrustFacade.swift` | Checked policy, audit and capability publication through canonical mutation owners |

public struct MacControlAuditEntry: Identifiable, Decodable, Sendable {
    public let id: String
    public var ts: String
    public var action: String
    public var detail: String?
    public var allowed: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case method
        case stderr
        case executedAt = "executed_at"
        case blocked
        case blockReason = "block_reason"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        id = try c.decode(String.self, forKey: .id)
        action = try c.decode(String.self, forKey: .method)
        ts = try c.decode(String.self, forKey: .executedAt)
        allowed = try c.decodeIfPresent(Bool.self, forKey: .blocked).map { !$0 }
        let reason = try c.decodeIfPresent(String.self, forKey: .blockReason)
        let stderr = try c.decodeIfPresent(String.self, forKey: .stderr)
        detail = [reason, stderr].compactMap { $0 }.first { !$0.isEmpty }
    }
}

public enum MacControlAuditLogRead: Sendable {
    case entries([MacControlAuditEntry], malformedLineCount: Int)
    case unreadable(String)

    fileprivate static func read(dataRoot: URL, limit: Int = 100) async -> Self {
        do {
            let details = try await ExperienceStore.at(dataRoot).details(.init(kinds: ["mac.act.audit"], limit: limit, newestFirst: true))
            var malformed = 0
            let entries = details
                .compactMap { detail -> MacControlAuditEntry? in
                    do {
                        return try JSONDecoder().decode(MacControlAuditEntry.self, from: detail.row)
                    } catch {
                        malformed += 1
                        return nil
                    }
                }
            return .entries(entries, malformedLineCount: malformed)
        } catch {
            return .unreadable(UserFacingError.cause(error, action: "read the audit log"))
        }
    }
}


@MainActor
@Observable
public final class TrustFacade {
    public nonisolated let dataRoot: URL
    private nonisolated let connectorActionStatuses: (@Sendable () async throws -> [String: String])?

    public private(set) var policy: TrustPolicy?
    public private(set) var policyReadError: String?
    @ObservationIgnored public var policyDidChange: (@MainActor () -> Void)?

    @ObservationIgnored private lazy var policyRead = LatestRead()
    @ObservationIgnored private var policyEvents: EventDeadlinePhysiology.ReadEvents?
    @ObservationIgnored private var policyWatcher: Task<Void, Never>?
    @ObservationIgnored private var settingsFeed: SettingsFeedProjection?

    public func bindSettingsFeed(_ feed: SettingsFeedProjection) {
        settingsFeed = feed
        publishSettings()
        guard policyWatcher == nil else { return }
        let path = TrustCenter.policyURL(dataRoot: dataRoot)
        policyWatcher = Task { [weak self] in
            let events = await EventDeadlinePhysiology.readEvents(paths: [path])
            self?.policyEvents = events
            _ = await self?.readPolicy()
            for await _ in events.stream {
                guard !Task.isCancelled, let self else { break }
                _ = await readPolicy()
            }
            await events.cancel()
        }
    }

    isolated deinit { policyWatcher?.cancel() }

    public func reconcilePolicy() async {
        if policy == nil || policyReadError != nil { _ = await readPolicy() }
        else { await policyEvents?.reconcile() }
    }

    private func publishSettings() { settingsFeed?.updateTrust(policy: policy, issue: policyReadError) }

    public func publishPolicy(_ saved: TrustPolicy?) {
        policyRead.write {
            policy = saved
            policyReadError = nil
            publishSettings()
        }
        policyDidChange?()
        Task { await capabilitiesDidChange?() }
    }

    private func readPolicy() async -> (raw: Result<[String: JSONValue], Error>, typed: Result<TrustPolicy, Error>) {
        var changed = false
        let result = await policyRead.read({
            let checked: Result<[String: JSONValue], Error>
            do { checked = .success(try await center.loadTrustPolicyChecked()) }
            catch { checked = .failure(error) }
            let typed: Result<TrustPolicy, Error> = await Task.detached(priority: .userInitiated) {
                Result { try TrustPolicy(policyObject: checked.get()) }
            }.value
            return (raw: checked, typed: typed)
        }, publish: { _, typed in
            switch typed {
            case .success(let value):
                if policy != value { policy = value; changed = true }
                if policyReadError != nil { changed = true }
                policyReadError = nil
            case .failure(let error):
                if policy != nil || policyReadError != error.localizedDescription { changed = true }
                policy = nil
                policyReadError = error.localizedDescription
            }
            publishSettings()
        })
        if changed { await capabilitiesDidChange?() }
        return result
    }

    @ObservationIgnored var capabilitiesDidChange: (@MainActor @Sendable () async -> Void)?
    public private(set) var latestCapabilityTrustEvaluation: CapabilityTrustEvaluation?
    @ObservationIgnored private let capabilityEvaluationRead = LatestRead()

    nonisolated static func catalogFiles(_ root: URL) -> [URL] {
        ["catalog/sources/sources.json", "catalog/trust/roots.json"].map { root.appendingPathComponent($0) }
    }

    @concurrent nonisolated func catalogReadError() async -> String? {
        let files = Self.catalogFiles(dataRoot)
        do {
            _ = try CapabilityCatalogStoreReader.loadCatalogSourcesChecked(at: files[0])
            _ = try CapabilityCatalogStoreReader.loadCapabilityTrustRootsChecked(at: files[1])
            return nil
        } catch { return error.localizedDescription }
    }

    public nonisolated init(
        dataRoot: URL,
        connectorActionStatuses: (@Sendable () async throws -> [String: String])? = nil
    ) {
        self.dataRoot = dataRoot
        self.connectorActionStatuses = connectorActionStatuses
    }

    public func checkCapabilityTrust(id: String) async throws -> CapabilityTrustEvaluation {
        let evaluation = try await capabilityEvaluationRead.read({ try await evaluateCapability(id: id) }, publish: {
            latestCapabilityTrustEvaluation = $0
        })
        await capabilitiesDidChange?()
        return evaluation
    }

    public nonisolated func notify(
        title: String, message: String, notificationCenterAdapter: any NotificationPosting, turn: Turn
    ) async throws -> Bool {
        try await runMacControl(action: .notify, body: [
            "title": .string(title), "message": .string(message),
        ], notificationCenterAdapter: notificationCenterAdapter, turn: turn).ok
    }

    public nonisolated func runMacControl(
        action: MacControlWorkbenchAction, body: [String: JSONValue], notificationCenterAdapter: any NotificationPosting, turn: Turn
    ) async throws -> MacControlResult {
        let client = makeMacControl(
            policyProvider: TrustCenterMacControlPolicyProvider(
                dataRoot: dataRoot, operatorOrigin: SecurityOriginContext(surface: "native_actions")),
            auditDataRoot: dataRoot,
            notificationCenterAdapter: notificationCenterAdapter
        )
        return try await client.dispatch(action: action.rawValue, body: body, turn: turn, context: .init(dataRoot: dataRoot))
    }

    nonisolated private var center: TrustCenter {
        TrustCenter(dataRoot: dataRoot)
    }

    public func load() async throws -> TrustPolicy {
        try await readPolicy().typed.get()
    }

    public nonisolated func auditLog(limit: Int = 100) async -> MacControlAuditLogRead {
        await MacControlAuditLogRead.read(dataRoot: dataRoot, limit: limit)
    }

    nonisolated func checkedPolicy() async throws -> (raw: [String: JSONValue], typed: TrustPolicy) {
        let result = await readPolicy()
        return (try result.raw.get(), try result.typed.get())
    }

    public nonisolated func snapshotData() async throws -> Data {
        let (raw, policy) = try await checkedPolicy()
        var snapshot = raw
        let accessMode = TrustAccessModeCapabilityCatalog.agentAccessMode(from: policy)
        snapshot["resolvedPreset"] = MobileTrustAction.Preset.matching(policy: policy, accessMode: accessMode)
            .map { .string($0.rawValue) } ?? .null
        snapshot["effectivePermissionLevel"] = .string(
            TrustAccessModeCapabilityCatalog.fullMacGrantIsActive(policy) ? "full_mac_os" : policy.permissionLevel)
        return try JSONValue.object(snapshot).serializedData(pretty: false)
    }

    public nonisolated func evaluateCapability(id: String) async throws -> CapabilityTrustEvaluation {
        try await capabilityTrust().evaluate(capabilityId: id)
    }

    nonisolated private func capabilityTrust() throws -> CapabilityTrust {
        guard let connectorActionStatuses else { throw CapabilityTrustError.unavailable }
        return CapabilityTrust(
            dataRoot: dataRoot, connectorActionStatuses: connectorActionStatuses
        )
    }
}


extension TrustFacade {
    public nonisolated static func autonomyKernel(for snapshot: TrustPolicyAuthorizationSnapshot) -> AutonomyKernelSummary {
        let policy = snapshot.policy
        let trustEnabled = policy["enableAutonomy"] == .bool(true)
        let refusal = PermissionLaw.workRefusal(policy: policy, for: .unattended(userAuthorizedRecovery: false))
        let enabled = refusal == nil
        let mode = policy["autonomyDefault"]?.stringValue

        let filePolicy = JSONValue.objectOrEmpty(policy["filePolicy"])
        let outside = filePolicy["outsideWorkspaceDefault"]?.stringValue
        let backupRequired = filePolicy["requireBackupBeforeWrite"] == .bool(true)

        return AutonomyKernelSummary(
            status: enabled ? "ok" : "off",
            mode: mode,
            enabled: enabled,
            disabledReason: refusal?.detail,
            guardrails: [
                KernelGuardrail(
                    id: "trust.enableAutonomy",
                    title: "Saved autonomy switch",
                    status: trustEnabled ? "ok" : "off"
                ),
                KernelGuardrail(
                    id: "file.outsideWorkspaceDefault",
                    title: "Outside-workspace file policy",
                    status: outside == "allow" ? "wide" : "guarded"
                ),
                KernelGuardrail(
                    id: "file.requireBackupBeforeWrite",
                    title: "Write backup requirement",
                    status: backupRequired ? "ok" : "warn"
                ),
            ]
        )
    }

}
