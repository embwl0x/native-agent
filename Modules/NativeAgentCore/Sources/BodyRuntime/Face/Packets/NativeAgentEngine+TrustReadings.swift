import AppKit
import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import DeskCore
import SenseCore
import PersistenceCore
// Blueprint: | `NativeAgentEngine+TrustReadings.swift` | What each granted source holds right now in one line, Trust's macOS grants (each with its own check, saying what pressing it reads or sends), activity, and what is read only when opened: how a request is checked, what needed the user, the Mac control audit, and the privacy map |

extension NativeAgentEngine {
    func trustGrantedReadings() async -> [String: String] {
        await withTaskGroup(of: (String, String?).self) { group in
            for source in GrantedReadings.sources {
                group.addTask { [dataRoot] in (source, await GrantedReadings.line(source, dataRoot: dataRoot)) }
            }
            var readings: [String: String] = [:]
            for await (source, line) in group { readings[source] = line }
            return readings
        }
    }

    func trustGrantsFace() async -> PartFace.Section {
        let (systemStatuses, mail) = await MainActor.run { (macIntegration.systemStatuses, macIntegration.currentMailReadiness()) }
        func ask(_ targets: [String], _ label: String = "Ask macOS") -> PartFace.Action {
            .init(id: "ask", label: label, role: .primary, doors: ["mac"],
                  call: PartFace.Call("trust.ask_grant", ["targets": .array(targets.map { .string($0) })]))
        }
        func open(_ target: String) -> PartFace.Action {
            .init(id: "open_settings", label: "Open System Settings", doors: ["mac"],
                  call: PartFace.Call("trust.grant_settings", ["target": .string(target)]))
        }
        let checks: [SystemPermissionCapability: (action: PartFace.Action, words: String)] = [
            .calendars: (.init(id: "check_calendar", label: "Read it now", doors: ["mac"],
                call: .init("calendar.upcoming", ["hours_ahead": .int(24), "limit": .int(5)])), "Read it now reads your next 24 hours."),
            .reminders: (.init(id: "check_reminders", label: "Read them now", doors: ["mac"],
                call: .init("reminders.due_today", ["limit": .int(10)])), "Read them now reads what is due today."),
            .notifications: (.init(id: "send_notification", label: "Send one now", doors: ["mac"], call: .init("trust.test_notification")),
                "Send one now puts a real notification on this Mac."),
        ]
        let permissions = try? await MacIntegrationPermissionStore(dataRoot: dataRoot).snapshotChecked()
        let again = PartFaces.tryAgain("grants", beside: true)
        var rows: [PartFace.Row] = []
        var unanswered: [String] = []
        let here = await SystemPermissionSense.onThisMac(), targets = here.filter { $0.capability != .automation }.map(\.id)
        for (target, reading) in await SystemPermissionPreflight.cardReadings(targets, mode: nil) {
            let gate = reading.capability, restart = reading.needsRestart
            let word = switch reading.status {
            case .granted: restart ? "On after one restart" : "Granted"
            case .unknown: "Unconfirmed"
            case .restricted: "Restricted"
            case .notDetermined: "Not asked yet"
            case .denied: "Off"
            }
            let source = SystemPermissionSense.named(target)?.source
            let read = source.map { permissions?.allows($0, mode: .read) == true } ?? true
            let detail = switch reading.status {
            case .granted where !read:
                permissions == nil ? "I couldn’t check the Read switch in Trust." : "Read is off in Trust → Apps and features."
            case .unknown: "I couldn't confirm this permission."
            case .restricted: "This Mac's administrator keeps it off."
            default: "Lets me " + gate.purpose + "."
            }
            if reading.canPrompt { unanswered.append(target) }
            let checkNow = reading.status == .granted && read ? checks[gate] : nil
            var actions: [PartFace.Action] = []
            if reading.canPrompt || (reading.status == .denied && SystemPermissionPreflight.keptInSettings.contains(gate)) {
                actions.append(ask([target]))
            }
            if let checkNow { actions.append(checkNow.action) }
            actions.append(open(target))
            if reading.status == .unknown { actions.append(again) }
            rows.append(.init(id: "grant." + gate.rawValue, title: gate.displayName,
                detail: [detail, checkNow?.words].compactMap { $0 }.joined(separator: " "),
                value: reading.limit ?? word, tone: restart ? .attention : reading.status == .granted ? .done : nil, actions: actions))
        }
        for sense in here where sense.capability == .automation {
            let app = sense.name, target = sense.id, state = systemStatuses[AppleScriptExecution.automationStatusKey(app: app)]
            let words = ["granted": "Granted", "denied": "Denied", "not_determined": "Not asked yet", "app_not_running": "I can tell once it's open"]
            if state == "not_determined" { unanswered.append(target) }
            let asks = state == "not_determined" || state == "app_not_running"
            rows.append(.init(id: "grant.automation." + app.lowercased(), title: "Automation for " + app,
                detail: app == "Mail" ? mail.next
                        ?? "Lets me read and work in Mail when you ask. Reading it also needs Full Disk Access."
                    : "Lets me " + sense.purpose + ".",
                value: state.map { words[$0] ?? $0.capitalized }, tone: state == "granted" ? .done : nil,
                actions: (asks ? [ask([target])] : [])
                    + (app == "Mail" ? [.init(id: "check_mail", label: "Check Mail", doors: ["mac"], call: .init("trust.check_mail"))] : [])
                    + [open(target)] + (state == nil || state == "unknown" ? [again] : [])))
        }
        if unanswered.count > 1 {
            rows.append(.init(id: "grant.all", title: "Ask for every prompt not yet answered",
                detail: "macOS asks for each in turn, here.",
                actions: [ask(unanswered, "Ask for each one")]))
        }
        return .init(id: "system", footer: "You grant access on this Mac. Your switches in Trust still apply. Text chat needs none of these.", rows: rows)
    }

    func trustActivityFace() async -> PartFace.Section {
        let state = await activityWatch.settingsReading()
        let full = (try? await trust.load()).map(TrustAccessModeCapabilityCatalog.fullMacGrantIsActive)
        var rows: [PartFace.Row] = []
        do {
            let policy = try state.policy.get()
            rows.append(trustFaceToggle("trust.activity_capture", "Record which apps you use", policy.captureEnabled,
                "I record the app in front and for how long. Off stops recording and history queries. Saved history stays.",
                asks: full == true || policy.allowModelAccess ? "Record which apps you use? I may answer from that history too." : nil))
            let titles = ActivityPolicy.TitleCapture(policy: policy)
            rows.append(.init(id: "activity.titles", title: "Window titles",
                detail: "Titles may reveal private information, even in a private browser window.",
                control: .choice([
                    .init(id: "apps", label: "App names only"), .init(id: "windows", label: "Window titles"),
                    .init(id: "browsers", label: "Window and browser titles")
                ], selected: titles == .appNamesOnly ? "apps" : titles == .windowTitles ? "windows" : "browsers",
                    confirm: "Change which window titles are recorded? Titles may reveal private information even after redaction.",
                    call: settingSetCall("trust.activity_titles"))))
            rows.append(full == true ? .init(id: "trust.activity_model_access", title: "Let me answer from activity history",
                detail: "Full Mac allows live activity even with recording off. What I use can reach your chat provider.",
                value: policy.captureEnabled ? "On" : "Recording is off")
                : .init(id: "trust.activity_model_access", title: "Let me answer from activity history",
                    detail: (full == nil ? "I couldn't read my saved permissions, so I can't say whether Full Mac allows this. " : "")
                        + "With access on, I can see live activity while you’re here even with recording off. What I use can reach your chat provider.",
                    value: policy.captureEnabled ? nil : policy.allowModelAccess ? "Live only" : "Recording is off",
                    control: policy.captureEnabled || policy.allowModelAccess ? .toggle(policy.allowModelAccess,
                        confirm: policy.allowModelAccess ? nil : "Let me use live and recorded activity in answers sent to your chat provider?",
                        call: settingSetCall("trust.activity_model_access")) : nil))
            rows.append(.init(id: "activity.retention", title: "Keep history for",
                detail: "Older history is deleted at cleanup. Shortening this removes the extra at the next cleanup.",
                control: .choice(SettingsActions.activityRetentionChoices.map { .init(id: $0, label: "\($0) days") },
                    selected: String(policy.retentionDays), confirm: "Change how long recorded activity is kept?",
                    call: settingSetCall("trust.activity_retention"))))
            let excluded = policy.excludedBundleIDs.subtracting(ActivityPolicy.alwaysExcludedBundleIDs).map { id in
                PartFace.Row(id: "activity.excluded." + id, title: Self.appName(id),
                    control: .toggle(true, confirm: "Allow activity recording for this app again?", call: settingSetCall("trust.activity_excluded_" + id)))
            }.sorted { ($0.title.lowercased(), $0.id) < ($1.title.lowercased(), $1.id) }
            if !excluded.isEmpty {
                rows.append(.init(id: "activity.excluded", title: "Apps I never record", value: String(excluded.count), rows: excluded))
            }
            rows.append(.init(id: "activity.exclude", title: "Exclude an app",
                detail: "I skip this app and delete its recorded activity.",
                actions: [.init(id: "exclude_app", label: "Choose an app on this Mac", doors: ["mac"], call: PartFace.Call("trust.exclude_app"))]))
        } catch {
            rows.append(.init(id: "activity.unavailable", title: "Activity settings unavailable", detail: error.localizedDescription, tone: .failed,
                              actions: [PartFaces.tryAgain("activity")]))
        }
        rows += state.issues.map { issue in
            .init(id: "activity.issue." + issue.id.uuidString, title: "Activity capture notice", detail: issue.message,
                at: NativeTimestampFormat.plainZulu(issue.occurredAt), tone: issue.severity == .notice ? .quiet : .failed)
        }
        if let purged = state.purged, purged > 0 {
            rows.append(.init(id: "activity.deleted", title: "Last deletion", value: "\(purged) \(purged == 1 ? "record" : "records") deleted"))
        }
        rows.append(.init(id: "activity.wipe", title: "Delete all recorded activity",
            detail: "I erase the activity history and its recovery logs. Earlier chats and notes stay. Recording keeps its setting.",
            actions: [.init(id: "wipe", label: "Delete everything", role: .destructive, call: PartFace.Call("history.clear"))]))
        return .init(id: "activity", footer:
            "Never records typed text, field contents or screenshots, or while locked or asleep. "
                + "I leave the activity database out of backups, exports and phone sync. "
                + "My own windows and the lock screen are always excluded.", rows: rows, folded: true)
    }

    static let trustRecordRows = PartFace.Section(id: "security", rows: [
        .init(id: "security.checks", title: "How a request is checked", detail: "Who may ask me from elsewhere, what must be signed, and what is logged.",
              expands: true),
        .init(id: "security_matters", title: "What needed you", detail: "Approvals whose outcome is still unconfirmed, then what you allowed “For this task”.",
              expands: true),
        .init(id: trustAsksItem, title: "What needed your approval or was blocked", expands: true),
        .init(id: "security_receipts", title: "Recent security log", expands: true),
        .init(id: "mac_audit", title: "Mac control audit", expands: true),
    ])

    static let trustAsksItem = "asks"
    static let trustItems = Set(trustRecordRows.rows.filter { $0.expands == true }.map(\.id) + ["privacy"])

    @concurrent func trustItemFace(_ item: String, request: FaceReadRequest) async throws -> PartFace {
        if Self.isCopyItem(item) { return try await copiesFace(item) }
        let section = switch item {
        case "security.checks": try await trustChecksItem()
        case "security_matters": try await trustMattersItem(request)
        case Self.trustAsksItem: try await trustDecisions(item, only: [.ask, .block], request: request,
            empty: "Nothing in the kept security history needed your approval or was blocked.")
        case "security_receipts": try await trustDecisions(item, request: request,
            empty: SecurityCenter(dataRoot: dataRoot).status(limit: 1).flags.first { $0.id == "audit_receipts" }?.detail ?? "Nothing is in the log yet.")
        case "mac_audit": try await trustAuditItem()
        default: trustPrivacyItem()
        }
        return .init(sections: [section])
    }

    private func trustChecksItem() async throws -> PartFace.Section {
        let status = try await SecurityCenter(dataRoot: dataRoot).status(limit: 10)
        let states = ["configured": "Set up", "limited": "Limited", "required": "Required", "partial": "Partly recorded", "unavailable": "Unavailable"]
        return .init(id: "security.checks", rows: status.flags.filter { $0.id != "security_center" }.map {
            .init(id: "security.flag." + $0.id, title: $0.title, detail: $0.detail, value: states[$0.status] ?? $0.status.capitalized)
        })
    }

    private func trustAuditItem() async throws -> PartFace.Section {
        switch await trust.auditLog(limit: 100) {
        case .entries(let entries, let malformed):
            .init(id: "mac_audit", style: .timeline, footer: malformed > 0 ? "Could not decode \(malformed) audit entries."
                    : entries.isEmpty ? "Nothing has been blocked yet." : nil,
                rows: entries.map { .init(id: "audit." + $0.id, title: $0.action, detail: $0.detail,
                    value: $0.allowed.map { $0 ? "Allowed" : "Blocked" } ?? "Outcome not recorded", at: $0.ts) })
        case .unreadable(let detail): throw PartCallError(code: "audit_unreadable", message: "I couldn't read the audit log. " + detail)
        }
    }

    private func trustMattersItem(_ request: FaceReadRequest) async throws -> PartFace.Section {
        let approvals = try await ApprovalInbox(root: dataRoot).list(filter: .all)
        let held = approvals.filter(\.outcomeUnconfirmed) + approvals.filter { $0.scope == "task" && $0.approvalDecision == .approved && !$0.outcomeUnconfirmed }
        let start: Int
        if let last = request.cursor {
            guard let place = held.firstIndex(where: { $0.id == last }) else {
                throw PartCallError(code: "collection_changed", message: "What needed you changed; read it again.")
            }
            start = place + 1
        } else { start = 0 }
        let page = held[start...].prefix(Self.trustPage), end = start + page.count
        return .init(id: "security_matters", style: .timeline,
            footer: held.isEmpty ? "No approval is unconfirmed and you have allowed nothing “For this task”."
                : "An act that later stood on one of these opens its card from the security log.",
            rows: page.map { approval in
                .init(id: "matters.approval." + approval.id, title: approval.call?.act ?? ToolActivityPresentation.title(approval.action),
                      detail: approval.grantWords ?? (approval.scope == "task" ? "Approved for this task" : "Approved for this call"),
                      value: approval.outcomeUnconfirmed ? "Unconfirmed" : approval.executionResultClass.receipt.label,
                      at: approval.resolvedAt ?? approval.createdAt, open: "approval:" + approval.id)
            },
            more: end < held.count ? page.last.map { .init(next: $0.id, total: held.count, revision: Self.trustCollectionRevision) } : nil,
            revision: Self.trustCollectionRevision)
    }

    private func trustPrivacyItem() -> PartFace.Section {
        let map = PrivacyMap(dataRoot: dataRoot, generatedAt: ManifestSigner.isoTimestamp(Date()))
        var rows: [PartFace.Row] = [
            .init(id: "privacy.root", title: "My data folder", detail: map.dataRoot),
            .init(id: "privacy.take", title: "Take your data with you",
                  detail: "Type /export in a Mac chat to save it. Ask me to export my memories and settings separately. Use Back up now to move me to another Mac."),
        ]
        var cloud = "iCloud Drive → " + CopyPlace.cloudParent().lastPathComponent
        do {
            if let home = try CopyHome.read(dataRoot) { cloud += " → " + home.folder }
        } catch { cloud += "\nI can’t tell which folder is mine. " + error.localizedDescription }
        rows.append(.init(id: "privacy.cloud", title: "Monthly copies",
            detail: "I make them while iCloud Drive is on. Turning it off affects every app and leaves earlier copies here.\n" + cloud))
        rows.append(.init(id: "privacy.remove", title: "Before removing me",
            detail: "Sign out, disconnect accounts and remove paired phones. Quit before deleting my data folder. Check earlier copies, exports and Keychain separately."))
        rows += map.categories.map {
            .init(id: "privacy." + $0.id, title: $0.title, detail: $0.contains + " · " + copyWords($0) + "\n" + $0.path,
                  value: $0.exportable ? "In export" : "Outside export", tone: $0.exportable ? .quiet : nil)
        }
        return .init(id: "privacy", style: .list, rows: rows)
    }

    private func copyWords(_ category: PrivacyCategory) -> String {
        guard let path = category.id == "persona" ? "persona" : NativeAgentWorkspaceRoot.relativePath(category.path, under: dataRoot.path), !path.isEmpty
        else { return "not in a copy of me" }
        return CopyLaw.isHeld(path) ? "in a copy of me, apart from keys" : "not in a copy of me"
    }

    private static func appName(_ bundle: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)?.deletingPathExtension().lastPathComponent
            ?? bundle.split(separator: ".").last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? bundle
    }
}
