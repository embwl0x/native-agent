import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `FeatureSurfaceRecord.swift` | `FeatureSurfaceRecord`, `featureSurfaceRecords`; Manifest reach. |



public struct FeatureSurfaceRecord: Codable, Sendable, Equatable {
    public var id: String
    public var sourceId: String
    public var name: String
    public var kind: String
    public var status: String
    public var description: String
    public var userTitle: String
    public var userLine: String
    public var triggers: [String]
    public var permissions: [String]
    public var riskClass: String
    public var autoload: Bool
    public var useCount: Int
    public var lastUsedAt: String?
    public var updatedAt: String
    public var endpoints: [String]

    public init(
        sourceId: String, name: String, description: String, userTitle: String, userLine: String, triggers: [String],
        permissions: [String], riskClass: String, updatedAt: String,
        endpoints: [String]
    ) {
        self.id = "feature:\(sourceId)"; self.sourceId = sourceId; self.name = name
        self.kind = "feature"; self.status = "ready"; self.description = description
        self.userTitle = userTitle; self.userLine = userLine
        self.triggers = triggers; self.permissions = permissions
        self.riskClass = riskClass; self.autoload = false
        self.useCount = 0; self.lastUsedAt = nil
        self.updatedAt = updatedAt; self.endpoints = endpoints
    }
}

extension FeatureSurfaceRecord {
    public func contextLookupJSON() -> JSONValue {
        .object([
            "id": .string(id),
            "sourceId": .string(sourceId),
            "name": .string(name),
            "kind": .string(kind),
            "status": .string(status),
            "description": .string(description),
            "triggers": .array(triggers.map { .string($0) }),
            "permissions": .array(permissions.map { .string($0) }),
            "riskClass": .string(riskClass),
            "autoload": .bool(autoload),
            "useCount": .int(Int64(useCount)),
            "lastUsedAt": lastUsedAt.map { JSONValue.string($0) } ?? .null,
            "updatedAt": .string(updatedAt),
            "endpoints": .array(endpoints.map { .string($0) }),
        ])
    }
}

public func featureSurfaceRecords(nowISO: String) -> [FeatureSurfaceRecord] {
    return [
        FeatureSurfaceRecord(
            sourceId: "mac_assistant_watch_setup",
            name: "Granted Senses",
            description: """
                Calendar, reminders, mail, Messages and shared folders the user granted, followed as they change, and scheduled reads beside them. A \
                source switched off in Trust or macOS is not read.
                """,
            userTitle: "What you let me follow",
            userLine: "I follow your calendar, reminders, mail, messages and shared folders as they change, each only while you allow it. A schedule adds a read of your choosing.",
            triggers: ["watch email", "watch calendar", "watch reminders", "monitor inbox", "assistant jobs", "mac assistant"],
            permissions: ["mac_control", "connector_read", "scheduler"],
            riskClass: "manifest_setup",
            updatedAt: nowISO,
            endpoints: []
        ),
        FeatureSurfaceRecord(
            sourceId: "chat_sessions",
            name: "Persistent Multi-Session Chat",
            description: "Restart-safe chat sessions with history, context receipts, Telegram session mapping, and typing state.",
            userTitle: "Conversations",
            userLine: "I keep each conversation and its history, Telegram chats included.",
            triggers: ["chat", "conversation", "session", "telegram chat"],
            permissions: [],
            riskClass: "app_data",
            updatedAt: nowISO,
            endpoints: ["app chat.send", "app chat.list", "app chat.search", "app chat.message"]
        ),
        FeatureSurfaceRecord(
            sourceId: "memory_system",
            name: "Layered Memory and Skill Memory Graph",
            description: "Layered memory retrieval, pin/delete controls, graph search, entity memory, vector status, and memory governance actions.",
            userTitle: "My memory",
            userLine: "I remember what matters and recall it when it helps; you can pin, correct or forget most of it.",
            triggers: ["remember", "memory", "recall", "graph search", "knowledge"],
            permissions: [],
            riskClass: "app_data",
            updatedAt: nowISO,
            endpoints: ["app memory.list", "app memory.rewrite", "app memory.forget", "app graph.search"]
        ),
        FeatureSurfaceRecord(
            sourceId: "personality_engine",
            name: "Persona Engine 2.0",
            description: "Selectable persona mode, trait sliders, compiled prompt packets, and living SOUL/VOICE/GROWTH/USER documents.",
            userTitle: "My personality and voice",
            userLine: "My personality and voice come from persona documents you can read and switch.",
            triggers: ["personality", "voice", "soul", "female", "male", "AI"],
            permissions: [],
            riskClass: "instruction",
            updatedAt: nowISO,
            endpoints: ["app persona.set", "app persona.read"]
        ),
        FeatureSurfaceRecord(
            sourceId: "skills",
            name: "Abilities",
            description: "The abilities you grow arrive as their own actions (authored.<id>); read their code with ability.read only for review.",
            userTitle: "Abilities I grow",
            userLine: "I grow abilities, and each one becomes an action I can use.",
            triggers: ["ability", "skill", "procedure", "run a skill", "repeatable workflow"],
            permissions: [],
            riskClass: "routine",
            updatedAt: nowISO,
            endpoints: ["app ability.list", "app ability.read", "app authored.<id>", "app ability.save", "app ability.validate", "app ability.enable"]
        ),
        FeatureSurfaceRecord(
            sourceId: "runnable_tools",
            name: "Sandboxed Runnable Tools",
            description: "JavaScript tools share the ability lifecycle, exact admission, ordinary Trust gates and explicit repair obligations.",
            userTitle: "Tools I write",
            userLine: "Tools I write in JavaScript are kept and run by the app the same way as my abilities.",
            triggers: ["tool", "script", "parse", "convert", "validate", "automate"],
            permissions: ["app_data_read"],
            riskClass: "sandboxed_tool",
            updatedAt: nowISO,
            endpoints: ["app ability.list", "app ability.save", "app ability.validate", "app authored.<id>"]
        ),
        FeatureSurfaceRecord(
            sourceId: "capability_foundry",
            name: "Capability Foundry",
            description: "Unified index for feature surfaces, skills, tools, and catalog packs without loading all bodies into context.",
            userTitle: "Looking up my features",
            userLine: "I look up my built-in features by name or by words in them, without reading them all.",
            triggers: ["capability", "what can you do", "feature", "tool list", "skill list"],
            permissions: [],
            riskClass: "read_only",
            updatedAt: nowISO,
            endpoints: ["app capabilities.lookup"]
        ),
        FeatureSurfaceRecord(
            sourceId: "proactive_autonomy",
            name: "Proactive Autonomy",
            description: "Durable goals, opportunity scoring, shadow/notify canaries, outcome receipts, and iOS inbox surfacing for the agent's own ideas.",
            userTitle: "Ways I can help",
            userLine: "On a schedule I scan for ways to help and bring what I find to you.",
            triggers: ["proactive", "ideas", "autonomy", "open loops", "help without asking"],
            permissions: [],
            riskClass: "notify_or_shadow",
            updatedAt: nowISO,
            endpoints: []
        ),
        FeatureSurfaceRecord(
            sourceId: "own_lines",
            name: "The Agent's Own Lines",
            description: """
                The agent's own lines on the job socket: agent.job with agent self runs a turn in its own work conversation, with the agent's tools, Trust \
                and present; instructions make a line a researcher, critic or specialist in place of the agent's persona. Several at once run side by side, \
                each ending as news where it started.
                """,
            userTitle: "My own lines of work",
            userLine: "I can run separate lines of my own work side by side; each comes back to me when it ends.",
            triggers: ["swarm", "subagent", "subagents", "multi-agent", "bug hunt", "parallel review", "review crew", "agent council", "line"],
            permissions: ["trust_center_inherited_tools"],
            riskClass: "trust_gated",
            updatedAt: nowISO,
            endpoints: ["app agent.job"]
        ),
        FeatureSurfaceRecord(
            sourceId: "research_browser",
            name: "Research and Browser Runtime",
            description: """
                SearXNG research, URL fetch/source capture, and live browser actions governed by Trust permissions and \
                approval requirements.
                """,
            userTitle: "Web research and browsing",
            userLine: "I search the web, read pages and drive a visible browser.",
            triggers: ["research", "search", "web", "browser", "source", "fetch"],
            permissions: ["network"],
            riskClass: "network_read",
            updatedAt: nowISO,
            endpoints: ["app web.search", "app web.read", "app browser.status", "app browser.open", "app browser.text", "app browser.links"]
        ),
        FeatureSurfaceRecord(
            sourceId: "connectors",
            name: "Connector Registry and Actions",
            description: "Telegram, SearXNG, local files, native surfaces, email, and calendar connector records with safe dry-run action receipts.",
            userTitle: "Connected services",
            userLine: "I reach the services you connect, such as Telegram, Slack, Shortcuts and shared folders.",
            triggers: ["connector", "telegram", "calendar", "email", "workspace", "local files"],
            permissions: ["network", "workspace_read"],
            riskClass: "approval_gated",
            updatedAt: nowISO,
            endpoints: []
        ),
        FeatureSurfaceRecord(
            sourceId: "trust_doctor",
            name: "Trust and Doctor",
            description: "Policy simulation, backups, provider repair, SearXNG autodetect, OAuth browser login, and support diagnostics.",
            userTitle: "Health checks and backups",
            userLine: "I run health checks, make backups, help you sign in to providers again and build support reports.",
            triggers: ["doctor", "repair", "safe", "permission", "trust", "backup", "oauth"],
            permissions: [],
            riskClass: "safety_surface",
            updatedAt: nowISO,
            endpoints: ["app doctor.run", "app setting.get", "app setting.set", "app backup.now", "app doctor.support_report", "app provider.sign_in"]
        ),
        FeatureSurfaceRecord(
            sourceId: "native_mac_power",
            name: "Native macOS Power",
            description: "App-owned runtime, native actions, notification readiness, App Intent registry, browser readiness, and local app state.",
            userTitle: "Working on your Mac",
            userLine: "I act on your Mac through its own actions, notifications and the browser.",
            triggers: ["mac", "native", "notification", "app intent", "daemon"],
            permissions: ["macos"],
            riskClass: "approval_gated",
            updatedAt: nowISO,
            endpoints: []
        ),
        FeatureSurfaceRecord(
            sourceId: "eval_release_ops",
            name: "Evals, Release, and Agent Ops",
            description: "Evaluation records, watchdog, runtime traces, production support exports, and ops health snapshots.",
            userTitle: "Work records for support",
            userLine: "I keep traces of how my work runs and can bundle them into an export or a support report.",
            triggers: ["eval", "test", "release", "watchdog", "ops", "trace", "support export"],
            permissions: [],
            riskClass: "read_only",
            updatedAt: nowISO,
            endpoints: ["app trace.recent", "app export.bundle"]
        ),
    ]
}
