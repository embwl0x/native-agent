import AppKit
import Combine
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import Observation
import PersistenceCore
import DeskCore
// Blueprint: | `MacIntegrationFacade.swift` | Publish the checked grants and whether Mail can be read |

@MainActor @Observable
public final class MacIntegrationFacade {
    struct SystemStatusesDidChange: BodyRootMessage {
        let root: URL
    }
    struct MailReadinessDidChange: BodySignal {}
    public nonisolated let dataRoot: URL
    public var permissions: [String: MacIntegrationPermission] {
        if case .success(let snapshot)? = checkedPermissions { return snapshot.permissions }
        return [:]
    }
    public private(set) var systemStatuses: [String: String] = [:]
    public private(set) var checkedPermissions: Result<MacIntegrationPermissionStore.Snapshot, Error>?
    private var remindersReadable: Bool? {
        guard let checkedPermissions, let grant = systemStatuses[MacIntegrationID.reminders] else { return nil }
        guard case .success(let snapshot) = checkedPermissions else { return false }
        return snapshot.allows(MacIntegrationID.reminders, mode: .read) && grant == LocalPIMConnectorActions.EventKitAuthorization.granted.rawValue
    }
    @ObservationIgnored private lazy var permissionRead = LatestRead()
    @ObservationIgnored private lazy var mailCheckRead = LatestRead()
    @ObservationIgnored private var permissionObservation: NotificationCenter.ObservationToken?
    @ObservationIgnored private var activationObservation: AnyCancellable?
    @ObservationIgnored private var permissionWatcher: FileChangeWatcher?

    @ObservationIgnored private var keptMailCheckStore: (check: (status: String, word: String, next: String?)?, under: [String: String])?
    private var keptMailCheck: (check: (status: String, word: String, next: String?)?, under: [String: String]) {
        get {
            if let kept = keptMailCheckStore { return kept }
            let saved = MacIntegrationFacade.savedMailCheck(dataRoot: dataRoot)
            let kept = (check: saved?.check, under: saved?.under ?? [:])
            keptMailCheckStore = kept
            return kept
        }
        set { keptMailCheckStore = newValue }
    }
    private var mailCheck: (status: String, word: String, next: String?)? {
        get { keptMailCheck.check }
        set { keptMailCheck.check = newValue }
    }
    private var mailCheckUnder: [String: String] {
        get { keptMailCheck.under }
        set { keptMailCheck.under = newValue }
    }
    private var mailPathGap: (status: String, word: String, next: String?)?
    private nonisolated static let mailCheckGrants = [AppleScriptExecution.automationStatusKey(app: "Mail"), "fullDiskAccess"]

    public nonisolated init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    private nonisolated static func mailCheckFile(_ dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("security/mail_check.json")
    }

    private nonisolated static func savedMailCheck(dataRoot: URL)
        -> (check: (status: String, word: String, next: String?), under: [String: String])? {
        guard let data = try? Data(contentsOf: mailCheckFile(dataRoot)),
              let saved = try? JSONDecoder().decode([String: String].self, from: data),
              let status = saved["status"], let word = saved["word"] else { return nil }
        return ((status, word, saved["next"]), saved.filter { mailCheckGrants.contains($0.key) })
    }

    nonisolated static let mailNeedsAccount = "I can’t see an account in Apple Mail."

    nonisolated static func mailReadPathGap() -> (status: String, word: String, next: String?)? {
        typealias Gap = (status: String, word: String, next: String?)
        let files = FileManager.default
        let library = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mail")
        let noAccount: Gap = ("needs_setup", mailNeedsAccount,
                              "For Apple Mail, turn on Mail in Internet Accounts and open Mail. Other apps and sites work separately.")
        let noAccess: Gap = ("needs_permission", "Needs Full Disk Access",
                             "Turn on NativeAgent in System Settings → Privacy & Security → Full Disk Access; Mail's index is read there.")
        let noIndex: Gap = ("needs_setup", "Apple Mail isn’t ready", "Open Apple Mail once, then check again.")
        func gap(_ error: Error, missing: Gap) -> Gap {
            guard let error = error as? CocoaError else { return ("unavailable", "Mail's store unreadable", error.localizedDescription) }
            if [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) { return missing }
            if error.code == .fileReadNoPermission { return noAccess }
            return ("unavailable", "Mail's store unreadable", error.localizedDescription)
        }
        let versions: [String]
        do { versions = try files.contentsOfDirectory(atPath: library.path) } catch { return gap(error, missing: noAccount) }
        guard let version = versions.compactMap({ $0.hasPrefix("V") ? Int($0.dropFirst()) : nil }).max() else { return noAccount }
        let store = library.appendingPathComponent("V\(version)")
        do { try FileHandle(forReadingFrom: store.appendingPathComponent("MailData/Envelope Index")).close() }
        catch { return gap(error, missing: noIndex) }
        do { return try files.contentsOfDirectory(atPath: store.path).contains { UUID(uuidString: $0) != nil } ? nil : noAccount }
        catch { return gap(error, missing: noAccount) }
    }

    private func keepMailCheck(_ check: (status: String, word: String, next: String?)?) {
        mailCheck = check
        mailCheckUnder = check == nil ? [:] : systemStatuses.filter { Self.mailCheckGrants.contains($0.key) }
        let file = Self.mailCheckFile(dataRoot)
        do {
            if let check {
                var saved = mailCheckUnder.merging(["status": check.status, "word": check.word]) { $1 }
                saved["next"] = check.next
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(saved).write(to: file, options: .atomic)
            } else if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        } catch {
            nativeLog("Mail check result not kept on disk: %@", error.localizedDescription)
        }
        NotificationCenter.default.post(Self.MailReadinessDidChange())
    }

    public func observePermissionChanges() {
        if let permissionObservation { NotificationCenter.default.removeObserver(permissionObservation) }
        permissionObservation = NotificationCenter.default.addObserver(for: MacIntegrationPermissionStore.DidChange.self) { [weak self] message in
            guard let self else { return }
            switch message {
            case .permissionsChanged(let root):
                guard root == nil || root?.standardizedFileURL == self.dataRoot.standardizedFileURL else { return }
                await self.refresh()
            case .preflightCompleted:
                await self.refresh()
            }
        }
        activationObservation = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .map { notice in
                let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                return PersonOnlyWindows.isOwnProcess(app?.pid)
            }
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refresh() }
            }
    }

    @discardableResult
    public func refresh() async -> Result<MacIntegrationPermissionStore.Snapshot, Error> {
        await refresh(afterRemindersDenial: false)
    }

    func refreshAfterRemindersDenial() async {
        _ = await refresh(afterRemindersDenial: true)
    }

    private func refresh(afterRemindersDenial: Bool) async -> Result<MacIntegrationPermissionStore.Snapshot, Error> {
        if permissionWatcher == nil {
            let permissions = dataRoot.appendingPathComponent("security/mac_integration_permissions.json")
            let watcher = await FileChangeWatcher.armed(paths: [permissions]) { [weak self] _ in
                Task { @MainActor in _ = await self?.refresh() }
            }
            if permissionWatcher == nil { permissionWatcher = watcher } else { watcher.cancel() }
        }
        let (result, _, _) = await permissionRead.read {
            let result: Result<MacIntegrationPermissionStore.Snapshot, Error>
            do { result = .success(try await MacIntegrationPermissionStore(dataRoot: dataRoot).snapshotChecked()) }
            catch { result = .failure(error) }
            let grants = await Self.readSystemStatuses()
            let gap = await Task.detached(priority: .userInitiated) { Self.mailReadPathGap() }.value
            return (result, grants, gap)
        } publish: { result, grants, gap in
            let remindersWereReadable = remindersReadable
            if case .success(let prior)? = checkedPermissions, case .success(let snapshot) = result,
               prior.permissions["mail"] != snapshot.permissions["mail"] { keepMailCheck(nil) }
            checkedPermissions = result
            let gapChanged = mailPathGap.map { [$0.status, $0.word, $0.next ?? ""] } != gap.map { [$0.status, $0.word, $0.next ?? ""] }
            mailPathGap = gap
            if mailCheck != nil, Self.mailCheckGrants.contains(where: { key in
                guard let live = grants[key], !["unknown", "app_not_running"].contains(live) else { return false }
                return mailCheckUnder[key] != live
            }) { keepMailCheck(nil) }
            let grantsChanged = systemStatuses != grants
            systemStatuses = grants
            if gapChanged { NotificationCenter.default.post(Self.MailReadinessDidChange()) }
            if grantsChanged { Self.SystemStatusesDidChange(root: dataRoot).post() }
            wakeRemindersAfterAccessRecovery(wasReadable: afterRemindersDenial ? false : remindersWereReadable)
        }
        return result
    }

    private func wakeRemindersAfterAccessRecovery(wasReadable: Bool?) {
        guard wasReadable == false, remindersReadable == true else { return }
        let root = dataRoot
        let signalledAt = ContinuousClock.now
        NativeAgentEngine.retainLaunchWork {
            await NativeAgentEngine.deliverEventKitWatch(ScheduledReads.remindersRecipeID, dataRoot: root, signalledAt: signalledAt)
        }
    }

    @concurrent private static func readSystemStatuses() async -> [String: String] {
        var statuses = ["speech_recognition": Self.badgeKey(SystemPermissionPreflight.status(.speechRecognition)),
            "microphone": Self.badgeKey(SystemPermissionPreflight.status(.microphone)),
            "calendar": LocalPIMConnectorActions.currentCalendarAuthorizationStatus(),
            "reminders": LocalPIMConnectorActions.currentReminderAuthorizationStatus(),
            "contacts": MacContactsExecutor.currentAuthorizationStatus(),
            "accessibility": SystemPermissionPreflight.status(.accessibility).rawValue,
            "screenRecording": await SystemPermissionPreflight.statusAsync(.screenRecording).rawValue,
            "fullDiskAccess": SystemPermissionPreflight.status(.fullDiskAccess).rawValue]
        for app in AppleScriptExecution.automationTargetApps {
            statuses[AppleScriptExecution.automationStatusKey(app: app)] = await AppleScriptExecution.automationStatus(app: app, ask: false)
        }
        return statuses
    }

    public func macIntegrationPermissionsSnapshot() async throws -> [String: [String: Bool]] {
        let snapshot = try await refresh().get()
        return snapshot.permissions.reduce(into: [:]) { projection, entry in
            var axes: [String: Bool] = [:]
            if MacIntegrationID.supportsRead(entry.key) { axes["read"] = entry.value.read }
            if MacIntegrationID.supportsWrite(entry.key) { axes["write"] = entry.value.write }
            projection[entry.key] = axes
        }
    }

    public func set(_ id: String, mode: MacIntegrationPermissionMode, allowed: Bool,
                    surface: String = "mac_ui", provenance: MacIntegrationPermissionMutationProvenance = .local()) async throws {
        do {
            let stored = try await MacIntegrationPermissionStore(dataRoot: dataRoot).setWithReceipt(
                integrationId: id, read: mode == .read ? allowed : nil, write: mode == .write ? allowed : nil,
                actionID: UUID().uuidString.lowercased(), surface: surface, provenance: provenance)
            permissionRead.write {
                let remindersWereReadable = remindersReadable
                if case .success(let snapshot)? = checkedPermissions { checkedPermissions = .success(snapshot.with(id, stored)) }
                if id == "mail" { keepMailCheck(nil) }
                wakeRemindersAfterAccessRecovery(wasReadable: remindersWereReadable)
            }
            mailCheckRead.write {}
            await refresh()
        } catch {
            await refresh()
            throw error
        }
    }

    public func mailReadiness(check: Bool) async -> (status: String, word: String, next: String?) {
        if check { await checkMail() }
        else { await refresh() }
        return currentMailReadiness()
    }

    public func checkMail() async {
        guard case .success(let snapshot) = await refresh(),
              snapshot.permissions["mail"]?.read == true else { return }
        _ = await mailCheckRead.read { () -> (status: String, word: String, next: String?) in
            let evidence: (status: String, word: String, next: String?)
            do {
                evidence = MailCheckWords.readiness(from: try await MacAssistantParts.verb("mail.recent", input: ["limit": .int(1)],
                    dataRoot: dataRoot, envelope: .personOnMac("mac_ui:mail.check")))
            } catch {
                evidence = (status: "failed", word: "Check failed", next: UserFacingError.cause(error, action: "check Mail"))
            }
            await refresh()
            return evidence
        } publish: { evidence in
            permissionRead.write { keepMailCheck(evidence) }
        }
    }

    func currentMailReadiness() -> (status: String, word: String, next: String?) {
        guard let checkedPermissions else {
            return ("unavailable", "Permission evidence unavailable", "Refresh Mac Integrations to read Mail access.")
        }
        switch checkedPermissions {
        case .failure(let error):
            return ("unavailable", "Permission evidence unavailable", error.localizedDescription)
        case .success(let snapshot):
            guard snapshot.permissions["mail"]?.read == true else {
                return ("needs_policy", "Read access off", "Enable read access in Mac Integrations.")
            }
        }
        switch systemStatuses[AppleScriptExecution.automationStatusKey(app: "Mail")] {
        case "denied"?:
            return ("needs_permission", "Needs macOS permission",
                    "Allow NativeAgent to control Mail in System Settings → Privacy & Security → Automation.")
        case "granted"?:
            if let mailPathGap { return mailPathGap }
            return mailCheck ?? ("ready", "Ready", nil)
        default:
            if let mailPathGap { return mailPathGap }
            if let mailCheck { return mailCheck }
            return ("probe_needed", "Needs check", "Use Check Mail to let NativeAgent read Mail.")
        }
    }

    public nonisolated static func badgeKey(_ status: SystemPermissionStatus) -> String {
        status == .notDetermined ? "not_determined" : status.rawValue
    }
}
