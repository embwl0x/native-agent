import MacNerves
import Foundation
import NativeAgentShared
import DeskCore
import SenseCore
import PersistenceCore
// Blueprint: | `NativeAgentEngine+TrustReadings.swift` | Trust's security, what needed the user before the recent log (unconfirmed approval outcomes and task approvals by action, scope and time; asks and blocks read from the kept history only when opened), live macOS grants (the reach and per-app Automation), watches and activity readings with source failures; each action its door call |

extension NativeAgentEngine {
    func trustWatchesFace() async -> PartFace.Section {
        let watchState = await macIntegration.watchState
        do {
            let status: MacAssistantStatusResult
            let issue: String?
            switch watchState {
            case .current(let response): (status, issue) = (response, nil)
            case .stale(let response, let message): (status, issue) = (response, "Last watch reading; refresh failed: " + message)
            case .loading:
                return .init(id: "watches", title: "Background watches", style: .note,
                    rows: [.init(id: "watches.reading", title: "Reading the background watches…", tone: .quiet)])
            case .unavailable(let message): throw PartCallError(code: "watches_unavailable", message: message)
            }
            var rows: [PartFace.Row] = status.watchTemplates.map { template in
                .init(id: "watch." + template.id, title: template.displayTitle,
                    detail: [template.displaySummary, template.readinessIssue ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"),
                    value: Self.watchStatusLabel(template.status))
            }
            rows += status.access.map { item in
                .init(id: item.id == "local_mail" ? "watches.mail" : "watch.access." + item.id,
                    title: item.title, detail: [item.detail, item.nextStep ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"),
                    value: Self.watchStatusLabel(item.status), open: item.id == "iphone_push" && item.status != "ready" ? "page:pairing" : nil,
                    actions: item.id == "local_mail" ? [.init(id: "check_mail", label: "Check Mail", doors: ["mac"],
                                                              call: PartFace.Call("trust.check_mail"))] : nil)
            }
            return .init(id: "watches", title: "Background watches", footer: status.summary + (issue.map { " " + $0 } ?? ""), rows: rows)
        } catch { return trustFaceFailure("watches", "Background watches", error) }
    }

    func trustSecurityFace() async -> (security: PartFace.Section, record: [PartFace.Section]) {
        let security: PartFace.Section
        var record: [PartFace.Section] = [await trustMattersFace()]
        do {
            let status = try await SecurityCenter(dataRoot: dataRoot).status(limit: 10)
            let mode = status.fullMac ? "Full Mac" : ["strict": "Strict", "balanced": "Balanced", "unavailable": "Unavailable"][status.mode]
            var rows: [PartFace.Row] = [
                .init(id: "security.mode", title: "Mode", value: mode),
                .init(id: "trust.developer_mode", title: "Developer mode",
                    detail: "Destructive actions on this Mac; the riskiest setting.", value: status.developerMode ? "On" : "Off"),
                { pause in PartFace.Row(id: pause.id, title: pause.title, detail: pause.detail,
                                        tone: status.killSwitchEnabled ? .attention : nil, control: pause.control) }(
                    trustFaceToggle("trust.pause_everything", "Pause everything", status.killSwitchEnabled,
                                    "On, every action stops until you lift it.", safe: true))
            ]
            let states = ["configured": "Set up", "limited": "Limited", "required": "Required", "partial": "Partly recorded", "unavailable": "Unavailable"]
            rows += status.flags.filter { $0.id != "security_center" }.map {
                .init(id: "security.flag." + $0.id, title: $0.title, detail: $0.detail, value: states[$0.status] ?? $0.status.capitalized)
            }
            security = .init(id: "security", title: "Security", rows: rows)
            record.append(.init(id: "security_receipts", title: "Recent security log", style: .timeline,
                footer: status.recentReceipts.isEmpty ? status.flags.first { $0.id == "audit_receipts" }?.detail : nil,
                rows: status.recentReceipts.map {
                    let verdict = switch $0.decision {
                    case .allow: "Allowed"
                    case .ask: "Asked you"
                    case .block: "Blocked"
                    }
                    return .init(id: "security.receipt." + $0.id, title: ToolActivityPresentation.title($0.tool), detail: $0.reason,
                        value: verdict, at: $0.at)
                }))
        } catch { security = trustFaceFailure("security", "Security", error) }
        switch await trust.auditLog(limit: 100) {
        case .entries(let entries, let malformed):
            record.append(.init(id: "mac_audit", title: "Mac control audit", style: .timeline,
                footer: malformed > 0 ? "Could not decode \(malformed) audit entries."
                    : entries.isEmpty ? "Nothing has been blocked yet."
                        : nil,
                rows: entries.map { .init(id: "audit." + $0.id, title: $0.action, detail: $0.detail,
                    value: $0.allowed.map { $0 ? "Allowed" : "Blocked" } ?? "Outcome not recorded", at: $0.ts) }))
        case .unreadable(let detail):
            record.append(.init(id: "mac_audit", title: "Mac control audit", rows: [
                .init(id: "audit.unavailable", title: "Could not read the audit log", detail: detail, tone: .failed)
            ]))
        }
        return (security, record)
    }

    func trustSystemFace() async -> PartFace.Section {
        let systemStatuses = await macIntegration.systemStatuses
        func ask(_ targets: [String], _ label: String = "Ask macOS") -> PartFace.Action {
            .init(id: "ask", label: label, role: .primary, doors: ["mac"],
                  call: PartFace.Call("trust.ask_grant", ["targets": .array(targets.map { .string($0) })]))
        }
        func open(_ target: String) -> PartFace.Action {
            .init(id: "open_settings", label: "Open System Settings", doors: ["mac"],
                  call: PartFace.Call("trust.grant_settings", ["target": .string(target)]))
        }
        var rows: [PartFace.Row] = []
        var off = 0
        let targets = SystemPermissionPreflight.frictionOrder(SystemPermissionPreflight.reach.map { "privacy:" + $0.rawValue })
        for (target, reading) in await SystemPermissionPreflight.cardReadings(targets, mode: nil) {
            let gate = reading.capability
            let path = "Turned on in " + SystemPermissionPreflight.settingsPath(gate) + "."
            if reading.status == .unknown {
                off += 1
                rows.append(.init(id: "grant." + gate.rawValue, title: gate.displayName,
                    detail: SystemPermissionPreflight.warningSummary(for: reading), value: "Unconfirmed", tone: .attention,
                    actions: [open(target)]))
            } else if reading.status != .granted {
                off += 1
                rows.append(.init(id: "grant." + gate.rawValue, title: gate.displayName, detail: path, value: "Not granted", tone: .attention,
                    actions: [ask([target]), open(target)]))
            } else {
                let restart = !SystemPermissionPreflight.launchPending([target]).isEmpty
                rows.append(.init(id: "grant." + gate.rawValue, title: gate.displayName, detail: path,
                    value: restart ? "Granted, takes effect after one restart" : "Granted", tone: restart ? .attention : .done,
                    actions: [open(target)]))
            }
        }
        for app in AppleScriptExecution.automationTargetApps {
            guard let bundle = AppleScriptExecution.automationTargetBundleIDs[app] else { continue }
            let id = "grant.automation." + app.lowercased(), title = "Automation for " + app, target = "applescript:" + bundle
            let detail = "macOS asks this in place, on the permission card with the other grants."
            guard let state = systemStatuses[AppleScriptExecution.automationStatusKey(app: app)] else {
                off += 1
                rows.append(.init(id: id, title: title, detail: detail, value: "Not read yet", tone: .attention, actions: [open(target)]))
                continue
            }
            let words = ["granted": "Granted", "denied": "Denied", "not_determined": "Not set", "app_not_running": "Unverified, app not running"]
            if state != "granted" { off += 1 }
            rows.append(.init(id: id, title: title, detail: detail, value: words[state] ?? state.capitalized,
                tone: state == "granted" ? .done : .attention,
                actions: ["not_determined", "unknown", "app_not_running"].contains(state) ? [ask([target]), open(target)] : [open(target)]))
        }
        rows.append(off == 0 ? PartFace.Row(id: "grant.all", title: "Every grant is on", tone: .done)
            : PartFace.Row(id: "grant.all", title: "Ask for every prompt not yet answered",
                detail: "Speech Recognition, Microphone, Calendar, Reminders, Contacts and app Automation ask in place; the switches above "
                    + "that macOS keeps in System Settings open there.",
                actions: [ask(MacIntegrationFrameworkPermission.allCases.map { "privacy:" + $0.capability.rawValue }
                    + AppleScriptExecution.automationTargetApps.compactMap { AppleScriptExecution.automationTargetBundleIDs[$0].map { "applescript:" + $0 } },
                    "Ask for each one")]))
        return .init(id: "system", title: "macOS grants", footer: "Separate from the Read and Write switches under Apps and features. Only you grant access, "
            + "in the foreground on this Mac; ordinary text chat needs none. My greeting raises one permission card for every grant still off; "
            + "Full Mac stays your own switch, under What I may do.", rows: rows)
    }

    func trustActivityFace() async -> PartFace.Section {
        let (controller, trustPolicy) = await MainActor.run { (activityWatch, trust.policy) }
        let state = await controller.settingsReading()
        var rows: [PartFace.Row] = []
        do {
            let policy = try state.policy.get()
            rows.append(trustFaceToggle("trust.activity_capture", "Record which apps you use", policy.captureEnabled,
                "Records the app in front and its duration. Nothing was recorded before you enabled it."))
            let titles = ActivityPolicy.TitleCapture(policy: policy)
            rows.append(.init(id: "activity.titles", title: "Window titles",
                detail: "Redaction removes shaped secrets, not private content. Browser titles include private browsing; macOS cannot reliably identify it.",
                control: .choice([
                    .init(id: "apps", label: "App names only"), .init(id: "windows", label: "Window titles"),
                    .init(id: "browsers", label: "Window and browser titles")
                ], selected: titles == .appNamesOnly ? "apps" : titles == .windowTitles ? "windows" : "browsers",
                    confirm: "Change which window titles are recorded? Titles may reveal private information even after redaction.",
                    call: settingSetCall("trust.activity_titles"))))
            let full = trustPolicy.map(TrustAccessModeCapabilityCatalog.fullMacGrantIsActive) == true
            rows.append(full ? .init(id: "trust.activity_model_access", title: "Let me answer from activity history",
                detail: "Full Mac allows it. When I answer from it, the answer goes to the chat's AI provider. The database stays on this Mac.",
                value: "On")
                : .init(id: "trust.activity_model_access", title: "Let me answer from activity history",
                    detail: "Answers reach the chat's AI provider; the database stays on this Mac. Recording must be on.",
                    value: !policy.captureEnabled ? "Recording is off" : nil,
                    control: policy.captureEnabled ? .toggle(policy.allowModelAccess,
                        confirm: policy.allowModelAccess ? nil : "Let me use recorded activity in answers sent to your chat provider?",
                        call: settingSetCall("trust.activity_model_access")) : nil))
            rows.append(.init(id: "activity.retention", title: "Keep history for",
                detail: "Older history is deleted at cleanup. Shortening this removes the extra at the next cleanup.",
                control: .choice(SettingsActions.activityRetentionChoices.map { .init(id: $0, label: "\($0) days") },
                    selected: String(policy.retentionDays), confirm: "Change how long recorded activity is kept?",
                    call: settingSetCall("trust.activity_retention"))))
            rows += policy.excludedBundleIDs.subtracting(ActivityPolicy.alwaysExcludedBundleIDs).sorted().map { id in
                .init(id: "activity.excluded." + id, title: id, value: "Excluded",
                    control: .toggle(true, confirm: "Allow activity recording for this app again?", call: settingSetCall("trust.activity_excluded_" + id)))
            }
            rows.append(.init(id: "activity.exclude", title: "Exclude an app",
                detail: "Skips the app before reading its name or title, and permanently deletes its recorded history.",
                actions: [.init(id: "exclude_app", label: "Choose an app on this Mac", doors: ["mac"], call: PartFace.Call("trust.exclude_app"))]))
        } catch {
            rows.append(.init(id: "activity.unavailable", title: "Activity settings unavailable", detail: error.localizedDescription, tone: .failed))
        }
        rows += state.issues.map { issue in
            .init(id: "activity.issue." + issue.id.uuidString, title: "Activity capture notice", detail: issue.message,
                at: NativeTimestampFormat.plainZulu(issue.occurredAt), tone: issue.severity == .notice ? .quiet : .failed)
        }
        if let purged = state.purged {
            rows.append(.init(id: "activity.deleted", title: "Last deletion", value: "\(purged) recorded spans deleted"))
        }
        rows.append(.init(id: "activity.wipe", title: "Delete all recorded activity",
            detail: "Permanently deletes the record, including recovery logs. Settings stay; if recording is on it keeps going.",
            actions: [.init(id: "wipe", label: "Delete everything", role: .destructive, call: PartFace.Call("history.clear"))]))
        return .init(id: "activity", title: "Activity capture", footer:
            "Never records typed text, field contents or screenshots, or while locked or asleep. "
                + "The history never leaves this Mac: no iCloud, backup or export. "
                + "My own windows and the lock screen are always excluded.", rows: rows)
    }

    private func trustMattersFace() async -> PartFace.Section {
        var rows: [PartFace.Row] = []
        do {
            let approvals = try await ApprovalInbox(root: dataRoot).list(filter: .all)
            let held = approvals.filter(\.outcomeUnconfirmed) + approvals.filter { $0.scope == "task" && $0.approvalDecision == .approved && !$0.outcomeUnconfirmed }
            rows += held.prefix(10).map { approval in
                .init(id: "matters.approval." + approval.id, title: approval.call?.act ?? ToolActivityPresentation.title(approval.action),
                      detail: approval.grantWords ?? (approval.scope == "task" ? "Approved for this task" : "Approved for this call"),
                      value: approval.outcomeUnconfirmed ? "Unconfirmed" : approval.executionResultClass.receipt.label,
                      at: approval.resolvedAt ?? approval.createdAt)
            }
        } catch {
            rows.append(.init(id: "matters.approvals.unavailable", title: "Could not read approvals", detail: error.localizedDescription, tone: .failed))
        }
        rows.append(.init(id: "matters.asks", title: "What asked you or was blocked", detail: "Read from the kept security history when opened.",
                          open: "page:trust/" + Self.trustAsksItem))
        return .init(id: "security_matters", title: "What needed you", style: .timeline,
            footer: "Approval outcomes still unconfirmed, then task approvals with the scope granted; which later acts used a task approval is not recorded.",
            rows: rows)
    }

    static let trustAsksItem = "asks"

    @concurrent func trustAsksFace() async throws -> PartFace {
        let store = ExperienceStore.at(dataRoot)
        var details: [ExperienceStore.Detail] = []
        for decision in ["ask", "block"] {
            var query = ExperienceStore.DetailQuery(kinds: ["consent"], limit: 20, newestFirst: true)
            query.holding = ["$.decision": "\"" + decision + "\""]
            details += try await store.details(query)
        }
        var rows: [PartFace.Row] = []
        var unreadable = 0
        for detail in details.sorted(by: { $0.seq > $1.seq }).prefix(20) {
            do {
                let row = try JSONValue.parse(detail.row)
                let receipt = try SecurityCenter.receiptSummary(row)
                rows.append(.init(id: "asks." + receipt.id, title: ApprovalWords.act(tool: receipt.tool, input: row.objectValue?["input_preview"]),
                                  value: receipt.decision == .ask ? "Asked you" : "Blocked", at: receipt.at))
            } catch { unreadable += 1 }
        }
        let footer = rows.isEmpty && unreadable == 0 ? "Nothing in the kept security history asked you or was blocked."
            : unreadable > 0 ? "\(unreadable) kept security entries could not be read." : nil
        return PartFace(title: "What asked you or was blocked", sections: [.init(id: Self.trustAsksItem, style: .timeline, footer: footer, rows: rows)])
    }

    private static func watchStatusLabel(_ status: String) -> String? {
        switch status {
        case "ready": "Ready"
        case "probe_needed": "Needs check"
        case "needs_policy": "Needs access"
        case "needs_permission": "Needs permission"
        case "needs_setup": "Needs setup"
        case "failed": "Failed"
        case "unavailable": "Unavailable"
        case "unknown": "Unknown"
        default: nil
        }
    }
}
