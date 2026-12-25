import Foundation
import NativeAgentShared
// Blueprint: | `PrivacyMap.swift` | Owner-aligned inventory and export scopes; phone projections stay distinct. |

public struct PrivacyCategory: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var path: String
    public var contains: String
    public var exportable: Bool
}

public struct PrivacyMap: Codable, Hashable, Sendable {
    public static let productionExportRelativePaths: [String] = [
        "trust",
        "memory",
        "skills",
        "abilities",
        "workflows",
        "catalog/registry.json",
        "catalog/sources/sources.json",
        "catalog/trust/roots.json",
        "capabilities",
        "persona",
        ".onboarded",
        "clock/times.json",
        "connectors/registry.json",
        "connectors/workspaces.json",
    ]

    public var dataRoot: String
    public var categories: [PrivacyCategory]
    public var generatedAt: String

    public init(dataRoot: URL, generatedAt: String) {
        self.dataRoot = dataRoot.path
        self.categories = Self.categories(dataRoot: dataRoot)
        self.generatedAt = generatedAt
    }

    private static func categories(dataRoot: URL) -> [PrivacyCategory] {
        struct Spec {
            var id: String
            var title: String
            var relativePath: String
            var detail: String
        }
        let specs: [Spec] = [
            Spec(id: "persona", title: "Persona", relativePath: "persona",
                detail: "persona documents an earlier version kept here, which the agent no longer reads"),
            Spec(id: "onboarding", title: "Onboarding", relativePath: "onboarding",
                detail: "pending completion/reset transactions; excluded from export and phone sync"),
            Spec(id: "onboarded", title: "Setup Completion", relativePath: ".onboarded",
                detail: "completion evidence carried by production export with the identity data; no raw phone sync"),
            Spec(id: "embeddings", title: "Embedding Settings", relativePath: "config/embeddings.json",
                detail: "local embedding backend selection; excluded from export and phone sync"),
            Spec(id: "user_prefs", title: "Quiet Hours", relativePath: "user_prefs.json",
                detail: "retained quiet-hour preferences; no production export or preferences-file phone snapshot"),
            Spec(id: "embedding_install", title: "Embedding Installation", relativePath: "extras",
                detail: "downloaded embedding model and resumable installation state; excluded from export and phone sync"),
            Spec(id: "notifications", title: "Notifications", relativePath: "notifications", detail: """
                live cards, archive, canonical APNs registrations and immutable notification publications; phone receives the live-card \
                projection and signed notification envelopes; excluded from export
                """),
            Spec(id: "trust", title: "Trust", relativePath: "trust",
                detail: "saved trust policy and preserved damaged-policy evidence; exported; phone receives the policy projection"),
            Spec(id: "task_ledger", title: "Retired Task Ledger", relativePath: "orchestration", detail: """
                retained events and compaction base. The task reader and writer are retired. Export and phone sync exclude them.
                """),
            Spec(id: "native_actions", title: "Native Actions", relativePath: "native_power/actions",
                detail: "native action receipts; excluded from phone sync"),
            Spec(id: "ability_fetches", title: "Ability Request Receipts", relativePath: "ability_fetches", detail: """
                outcomes of an ability's modifying web requests (reads keep none), so they are never blindly repeated; excluded from phone \
                sync
                """),
            Spec(id: "tool_results", title: "Saved Results and Pictures", relativePath: "tool_results", detail: """
                whole results the agent read in parts and every picture it was shown, screenshots included, kept seven days so it can reread \
                or send them; excluded from export and phone sync
                """),
            Spec(id: "page_shots", title: "Page Pictures", relativePath: "diagnostics/page_shots",
                detail: "PNG page pictures returned to callers; excluded from phone sync"),
            Spec(id: "layout", title: "Layout", relativePath: "ui", detail: """
                surface layout and previous revision; no production export; phone sync projects the current layout as ui_layout.json
                """),
            Spec(id: "window_picture", title: "Last Picture of the Window", relativePath: WindowPicture.folder, detail: """
                the last stretch of recent conversations, pages at rest and the conversation list, drawn as the window opens; one \
                conversation's goes when it is cleared or archived; excluded from export, copies and phone sync
                """),
            Spec(id: "window_words", title: "Unsent Words", relativePath: WindowPicture.wordsFolder, detail: """
                drafts, their files and messages not known to have gone, kept until they are sent or removed, an archived \
                conversation's with it; excluded from export, copies and phone sync
                """),
            Spec(id: "her_screen", title: "My Screen", relativePath: "her_screen", detail: """
                stable screen names, touched items, last-seen marks, acknowledgement stamps, what each app's controls did when pressed and retained \
                quarantine bytes; no production export or phone sync
                """),
            Spec(id: "memory", title: "Memory", relativePath: "memory", detail: """
                my identity, memories, their connections and dreams. I leave dreams out of the export
                """),
            Spec(id: "chat", title: "Chat", relativePath: "chat", detail: """
                conversations, archives, saved results, pins and my private notes for each chat. Use /export in a Mac chat to save a copy
                """),
            Spec(id: "context", title: "Context", relativePath: "context", detail: "derived ContextFlow SQLite generations, session directives and update-delivery notes"),
            Spec(id: "activity", title: "Activity", relativePath: "activity",
                detail: "activity events and their runtime receipts; selected by support bundles"),
            Spec(id: "mac_control", title: "Mac Control", relativePath: "mac_control", detail: """
                operation records, operator-provisioned trusted nodes and retained remote receipts; no export or phone copy
                """),
            Spec(id: "dream_diary", title: "Dream Work", relativePath: "dream_diary",
                detail: """
                pending dream work journals and the dream run lock, and any diary Markdown the earlier form left, never read again; no \
                production export or diary phone snapshot
                """),
            Spec(id: "desk", title: "Desk", relativePath: "desk", detail: """
                work operations, compaction base, archive, holds, nag configuration, and cadence statistics; excluded from production export; \
                phone sync carries Desk projections only
                """),
            Spec(id: "studio", title: "Studio", relativePath: "studio", detail: """
                journal and archives, amendments, consults, canon and recall counters, working shelf, graph backfill marker and relation \
                audit; no archive inputs or phone snapshot
                """),
            Spec(id: "agents", title: "Agents", relativePath: "agents", detail: """
                peer, conversation and wake state and SQLite contact tasks, including credential-bearing peer configuration; phone receives \
                helper projections; no production export
                """),
            Spec(id: "slack", title: "Slack", relativePath: "slack", detail: """
                Slack configuration, session bindings, errors and inbound delivery journal; no production export or raw Slack phone snapshot
                """),
            Spec(id: "builder_audit", title: "Builder Audit", relativePath: "builder_audit", detail: "builder JSON receipts and installer logs"),
            Spec(id: "restart_audit", title: "Restart Audit", relativePath: "restart_audit", detail: "restart receipts and cooldown stamp"),
            Spec(id: "from_codex", title: "Codex Replies", relativePath: "from_codex", detail: "bounded prompt/reply audits and last-message files"),
            Spec(id: "generated_images", title: "Generated Images", relativePath: "generated_images",
                detail: "generated image bytes, receipts and Codex working files; chat delivers selected attachments"),
            Spec(id: "phone_photos", title: "Phone Photos", relativePath: "generated/phone",
                detail: "received JPEGs; no production export or raw phone sync"),
            Spec(id: "codex_child_home", title: "Codex Child Home", relativePath: "codex_child_home",
                detail: "private child-process credentials and session files"),
            Spec(id: "bridge_codex", title: "Codex Bridge", relativePath: "codex-nativeagent-bridge", detail: "private inbox, history and reply jobs"),
            Spec(id: "bridge_claude", title: "Claude Bridge", relativePath: "claude-bridge", detail: "private inbox and delivery state"),
            Spec(id: "bridge_omp", title: "OMP Bridge", relativePath: "omp-bridge", detail: "private inbox and delivery state"),
            Spec(id: "bridge_worktrees", title: "Builder Worktrees", relativePath: "nativeagent-builder-worktrees",
                detail: "working-directory and continuity-token pointers"),
            Spec(id: "bots", title: "Helpers", relativePath: "bots", detail: """
                definitions, run state, spend and saved results; phone receives helper projections; no production export
                """),
            Spec(id: "rem_proposals", title: "REM Proposals", relativePath: "rem_proposals.jsonl",
                detail: "proposal feed; no production export or REM phone snapshot"),
            Spec(id: "rem_proposals_base", title: "REM Proposal Base", relativePath: "rem_proposals_base.json",
                detail: "proposal compaction base; no production export or REM phone snapshot"),
            Spec(id: "rem_pins", title: "REM Pins", relativePath: "rem_pins.json",
                detail: "proposal pin index; no production export or REM phone snapshot"),
            Spec(id: "agent_completion", title: "Agent Conversation Records", relativePath: "agent-conversations", detail: """
                Dot admissions, and the completion records an earlier version left; no production export or raw phone snapshot
                """),
            Spec(id: "asked", title: "What Others Asked", relativePath: "asked", detail: """
                what contacts and the phone asked of the agent and what became of each: task and reply records, message digests and the \
                answers of the last 30 days; stays on this Mac; no production export or raw phone snapshot
                """),
            Spec(id: "activity_watch", title: "Activity Capture", relativePath: "activity_watch",
                detail: "which apps you used and for how long, with window titles if enabled. Clear this in Trust → Activity capture"),
            Spec(id: "approvals", title: "Approvals", relativePath: "workflows/approvals", detail: "approval requests and resolved decisions"),
            Spec(id: "security", title: "Security", relativePath: "security", detail: """
                Mac integration permission authority and preserved repair evidence; no export; phone receives effective permission axes only
                """),
            Spec(id: "browser_runs", title: "Browser Runs", relativePath: "native_power/browser/runs.json", detail: "browser operation records"),
            Spec(id: "chrome", title: "Chrome Tabs", relativePath: "chrome",
                detail: "ChromeControlRuntime conversation-to-tab mapping; no archive inputs or phone snapshot"),
            Spec(id: "browser_ipc", title: "Browser Discovery", relativePath: "browser_ipc.json", detail: """
                BrowserIPCServer endpoint and token descriptor for external clients and Doctor readiness events; no archive inputs or phone \
                copy
                """),
            Spec(id: "browser_ipc_token", title: "Retained Browser Token", relativePath: "browser_ipc_token", detail: """
                retired duplicate token file; no in-app reader or writer; credential exclusions keep retained bytes out of archive inputs and \
                phone sync
                """),
            Spec(id: "phone_senses", title: "Phone Readings", relativePath: PhoneSenseHistory.relativePath,
                detail: "I keep recent readings and setup reports from your phone, including coordinates when you share location"),
            Spec(id: "phone_sense_check", title: "Phone Setup Check", relativePath: PhoneSenseHistory.checkPath,
                detail: "When your phone last confirmed the same setup"),
            Spec(id: "phone_places", title: "Phone Places", relativePath: PhonePlaceHistory.relativePath,
                detail: "I keep recent arrivals and departures with the names of places you share"),
            Spec(id: "paired_phones", title: "Paired Phones", relativePath: "paired_phones.json", detail: "paired-phone public keys and local approval status"),
            Spec(id: "connectors", title: "Connectors", relativePath: "connectors", detail: "connector registry, workspace records, and action receipts"),
            Spec(id: "oauth_tokens", title: "OAuth Tokens", relativePath: "oauth_tokens", detail: "connector OAuth token material"),
            Spec(id: "secrets", title: "Secrets", relativePath: "secrets", detail: "secret-bearing local runtime state"),
            Spec(id: "senses", title: "Sense Storage", relativePath: "senses",
                detail: "part notebooks and retained sense files; excluded from production export and phone sync"),
            Spec(id: "sense_ledger", title: "Sense Wall Ledger", relativePath: "senses/ledger",
                detail: "private local wall history and growth needs — never exported, shared, or synced"),
            Spec(id: "sense_news", title: "Unread Sense News", relativePath: "senses/news",
                detail: "private pending news and delivery deduplication — never exported, shared, or synced"),
            Spec(id: "sense_granted", title: "What Granted Sources Last Held", relativePath: "senses/granted", detail: """
                digests of calendar, reminders, mail and message items and the words of calendar items and reminders, to tell what changed, and \
                the words of a change until the agent has been told it — \
                never exported, shared, or synced
                """),
            Spec(id: "providers", title: "Providers", relativePath: "providers", detail: "provider auth/configuration state"),
            Spec(id: "codex_home", title: "Codex Home", relativePath: "codex_home", detail: "app-owned Codex auth and session files"),
            Spec(id: "abilities", title: "Abilities", relativePath: "abilities",
                detail: "authored tools, skills, and senses: current, previous, and proposed files plus run state"),
            Spec(id: "tools", title: "Tools", relativePath: "tools", detail: "local manifest signing key"),
            Spec(id: "skills", title: "Skills", relativePath: "skills", detail: "resumable part runs"),
            Spec(id: "procedures", title: "Saved Procedures", relativePath: "living_fabric/procedures", detail: """
                reviewed artifacts, activation authority, revalidation and invocation evidence; no production export or phone sync
                """),
            Spec(id: "workflows", title: "Workflows", relativePath: "workflows", detail: "workflow templates, approvals, and retained retired run history"),
            Spec(id: "clock", title: "Clock", relativePath: "clock", detail: "declared times and their delivery or withdrawal evidence"),
            Spec(id: "triggers", title: "Triggers", relativePath: "triggers",
                detail: "config and last-fire state; no production export or trigger-file phone snapshot"),
            Spec(id: "telegram", title: "Telegram", relativePath: "telegram", detail: """
                Telegram configuration, offsets, sessions, receipts and recovery evidence; support includes state.json; phone receives \
                settings/status projections
                """),
            Spec(id: "icloud", title: "iCloud Bridge", relativePath: "icloud", detail: "iCloud bridge delivery receipts and sync state, and the transactions an earlier version left"),
            Spec(id: "notify_edges", title: "Notification Edges", relativePath: "notify",
                detail: "attention delivery and notification deduplication ledgers; no production export or phone sync"),
            Spec(id: "mobile_snapshot_cache", title: "Phone Sync Cache", relativePath: "mobile_snapshot_cache",
                detail: "phone snapshots, and the action records an earlier version left; no export"),
            Spec(id: "improvements", title: "Self Improvement", relativePath: "improvements", detail: "records an earlier version left"),
            Spec(id: "benchmark", title: "Retained Benchmarks", relativePath: "body/benchmark",
                detail: "orphaned benchmark receipts; no live reader or writer; excluded from export and phone sync; retained for the user to decide"),
            Spec(id: "self_improvement", title: "Weekly Improvement", relativePath: "self_improvement",
                detail: "run requests, cadence and digests; no production export or weekly-state phone snapshot"),
            Spec(id: "backups", title: "Copies on This Mac", relativePath: "backups", detail: """
                copies of the agent made on this Mac while iCloud Drive is off, restore points an earlier version made, and which iCloud \
                Drive folder holds the daily copies
                """),
            Spec(id: "production", title: "Exports and support files", relativePath: "production", detail: "exports and support bundles"),
            Spec(id: "logs", title: "Logs", relativePath: "logs", detail: "runtime logs and diagnostic output"),
            Spec(id: "crash_reports", title: "Crash Reports", relativePath: "crash_reports", detail: "submitted crash report payloads"),
            Spec(id: "catalog", title: "Capability Catalog", relativePath: "catalog", detail: """
                saved sources and trust roots, retained pack records, receipts and hidden pack signing key; inventory counts regular hidden \
                files; no pack identity creation or availability projection; no raw phone snapshot
                """),
            Spec(id: "capabilities", title: "Capability Files", relativePath: "capabilities",
                detail: "retained capability files; no raw phone snapshot"),
            Spec(id: "graphs", title: "Graph Files", relativePath: "graphs", detail: "retained graph files; no raw phone snapshot"),
            Spec(id: "routing", title: "Routing Files", relativePath: "routing", detail: "retained routing files; no raw phone snapshot"),
            Spec(id: "make", title: "Make", relativePath: "make", detail: """
                versioned artifact bytes and metadata; no archive inputs or raw phone snapshot; selected artifacts export separately with \
                their prompt sidecar
                """),
            Spec(id: "experiences", title: "Experience Record", relativePath: "experiences/experiences.sqlite", detail: """
                experiences, repair obligations and one-week body details, including turn events, audits, caring.appraisal and \
                caring.dosing; a copy of the agent holds experiences, events, addresses and retained attention details; other details \
                stay on the Mac; excluded from export and raw phone sync
                """),
            Spec(id: "cognition", title: "Cognition", relativePath: "cognition", detail: """
                organism/substrate state, human-turn timing, and repair copies written by their owner; excluded from archive inputs; phone \
                receives the living status projection
                """),
            Spec(id: "runs", title: "Runs", relativePath: "runs",
                detail: "run ledger; excluded from archive inputs; phone receives a bounded run projection"),
            Spec(id: "build_launch", title: "Build Identity", relativePath: "build_launch.json",
                detail: "build and launch identity; excluded from archive inputs; no direct phone copy"),
            Spec(id: "doctor", title: "Doctor Reports", relativePath: "doctor", detail: """
                DoctorReadout measured reports; support copies this tree; excluded from direct phone copy; phone health.json is a separate \
                process-health projection
                """),
            Spec(id: "auto_doctor", title: "Doctor Configuration", relativePath: "auto_doctor",
                detail: "optional Doctor scheduling configuration read by DoctorReadout; excluded from archive inputs and phone sync"),
            Spec(id: "runtime", title: "Runtime Reports", relativePath: "runtime",
                detail: """
                local runtime state and any leftover retired hardening report; the app no longer decodes the report; support copies this \
                tree; excluded from direct phone copy
                """),
            Spec(id: "release", title: "Release Reports", relativePath: "release",
                detail: "release reports; support copies this tree; excluded from direct phone copy"),
            Spec(id: "cutover", title: "Cutover Records", relativePath: "cutover",
                detail: "retained cutover records; support copies this tree; excluded from direct phone copy"),
            Spec(id: "body", title: "Learning Receipts", relativePath: "body",
                detail: "retained body records; support selects learning_receipts.jsonl; excluded from direct phone copy"),
            Spec(id: "install", title: "Install Identity", relativePath: "install",
                detail: "InstallPaths public data-root marker; excluded from archive inputs and phone sync"),
            Spec(id: "workspace", title: "Workspace", relativePath: "workspace", detail: """
                work files owned by tools at the resolved workspace; caller-authored files and transient bridge reply directories; not \
                independently selected for archive inputs or phone directory replication; a copy of the agent holds it only when it lies \
                within the data root
                """),
            Spec(id: "bridge_config", title: "Local Bridge Configuration", relativePath: "bridge-config",
                detail: "relocated-install IPC configuration and credentials; excluded from archive inputs and phone sync"),
            Spec(id: "config", title: "Local Configuration", relativePath: "config",
                detail: "local configuration files; excluded from archive inputs and direct phone copy"),
            Spec(id: "research", title: "Research Files", relativePath: "research", detail: """
                search configuration, fetched sources and lab runs; excluded from archive inputs and direct phone copy
                """),
            Spec(id: "native_power", title: "Mac Action Files", relativePath: "native_power", detail: """
                Mac action receipts, browser operations/receipts and disposable source/link/PNG captures, intent and notification files, and \
                retained unused browser profile; no archive inputs or direct phone copy
                """),
            Spec(id: "nextgen", title: "Retained Action Files", relativePath: "nextgen",
                detail: "retained action and remote files; excluded from archive inputs and direct phone copy"),
            Spec(id: "self_worktrees", title: "Retained Worktrees", relativePath: "self_worktrees", detail: """
                retained worktrees; excluded from archive inputs and direct phone copy
                """),
            Spec(id: "llm", title: "LLM Files", relativePath: "llm",
                detail: "live provider probe receipts and retained LLM files; excluded from archive inputs and direct phone copy"),
            Spec(id: "provider_vitals", title: "Provider Vitals", relativePath: "telemetry/provider_vitals.json",
                detail: "provider latency and failure summaries; no production export or raw phone sync"),
            Spec(id: "diagnostics", title: "Diagnostics", relativePath: "diagnostics", detail: "cutoff output and runtime diagnostic artifacts"),
        ]
        return specs.map { spec in
            let selected = productionExportRelativePaths.compactMap { path in
                NativeAgentWorkspaceRoot.relativePath(path, under: spec.relativePath) != nil ? path
                    : NativeAgentWorkspaceRoot.relativePath(spec.relativePath, under: path) != nil ? spec.relativePath : nil
            }
            let path: URL
            switch spec.id {
            case "persona": path = PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)
            case "workspace": path = NativeAgentWorkspaceRoot.resolve(dataRoot: dataRoot)
            case let id where id.hasPrefix("bridge_") && id != "bridge_config":
                path = InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot).appendingPathComponent(spec.relativePath)
            default: path = dataRoot.appendingPathComponent(spec.relativePath)
            }
            return PrivacyCategory(
                id: spec.id,
                title: spec.title,
                path: path.path,
                contains: "\(spec.detail); \(itemSummary(path)); export includes: \(selected.isEmpty ? "none" : selected.joined(separator: ", "))",
                exportable: !selected.isEmpty
            )
        }
    }

    private static func itemSummary(_ path: URL) -> String {
        let fm = FileManager.default
        let root: URLResourceValues
        do { root = try path.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) }
        catch CocoaError.fileReadNoSuchFile { return "not present" }
        catch { return "inventory unavailable: \(error.localizedDescription); repair access to \(path.path)" }
        if root.isDirectory == false {
            guard let bytes = root.fileSize else { return "1 file; size unavailable" }
            return "1 file, \(sized(Int64(bytes)))"
        }
        guard root.isDirectory == true else { return "inventory unavailable: item type could not be read" }
        var failures: [String] = []
        guard let enumerator = fm.enumerator(
            at: path,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            errorHandler: { url, error in
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                return true
            }
        ) else {
            return "directory present; inventory unavailable; repair access to \(path.path)"
        }
        var files = 0
        var bytes: Int64 = 0
        for case let url as URL in enumerator {
            guard files < 10_000 else { break }
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard let regular = values.isRegularFile else {
                    failures.append("\(url.lastPathComponent): item type unavailable")
                    continue
                }
                guard regular else { continue }
                files += 1
                guard let size = values.fileSize else {
                    failures.append("\(url.lastPathComponent): size unavailable")
                    continue
                }
                bytes += Int64(size)
            } catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        let incomplete = failures.isEmpty ? ""
            : "; incomplete inventory (\(failures.count) unreadable item(s)): \(failures.prefix(3).joined(separator: "; ")); repair access and reload"
        if files >= 10_000 {
            return "10,000+ files, \(sized(bytes)) scanned; inventory capped\(incomplete)"
        }
        return "\(files.formatted()) file\(files == 1 ? "" : "s"), \(sized(bytes))\(incomplete)"
    }

    private static func sized(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
