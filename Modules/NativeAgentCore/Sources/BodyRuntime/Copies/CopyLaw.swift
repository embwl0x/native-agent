import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CopyLaw.swift` | One law of what a copy holds, what stays on this Mac, what is rebuilt, which folders anything can make again, which logs alone may stay behind in a crossing, and where no link may stand; the capture, the reader and the way back all ask it |

enum CopyLaw {
    enum Standing: Equatable { case held, stays, rebuilt, looksLikeKey }

    static let lookedLikeKey = "its name looks like a key or a password"
    static let madeAgainWords = "a folder its own tools make again, such as packages, a build or a cache"

    private static let keyStores: Set<String> = [
        "security", "secrets", "oauth_tokens", "oauth_apps", "claude-bridge", "nextgen/remote",
    ]
    private static let providerFiles: Set<String> = ["providers/active.json", "providers/surfaces.json"]
    private static let thisMac: Set<String> = [
        "trust", ApprovalInbox.folderName, "paired_phones.json", "icloud",
        "mobile/signed_peer_evidence.json", "install", "life-id", "background_lease.json", "build_launch.json", "backups",
        "extras", "production", "activity_watch", "logs", "diagnostics", "crash_reports", "ui-frames", "mobile_snapshot_cache",
        "traces", "turn_traces", "body", "builder_audit", "memory/backups", "cognition/caring_appraisals.jsonl",
        "context/feedback.jsonl", "mac_control_audit.jsonl", "slack/receipts.jsonl", "scheduler/retired.jsonl",
        "mobile_push/apns_outcomes.jsonl", "doctor/repair_receipts.jsonl", "senses/ledger", "senses/news", "senses/granted", "ability_fetches", "tool_results",
        "mac_control/trusted_remote_nodes.json", "agents/peers.json", "agents/peer-claims", "agents/a2a-receipts", "asked", WindowPicture.wordsFolder, MacChatFiles.folders,
    ]
    private static let madeAgain: Set<String> = [
        "node_modules", ".venv", "__pycache__", ".build", "DerivedData", ".gradle", ".next", ".nuxt", ".turbo", ".parcel-cache", ".tox", ".cache",
    ]
    private static let environment: Set<String> = [
        "pyvenv.cfg", "bin", "lib", "lib64", "include", "share", "etc", "man", "CACHEDIR.TAG", ".gitignore", ".lock", ".DS_Store",
    ]
    private static let derived: Set<String> = ["chat/index", "chat/transcript_restore_epoch.json", NextLife.marker, CopyHistory.filename, WindowPicture.folder]
    private static let logs: Set<String> = [
        "logs", "diagnostics", "crash_reports", "traces", "turn_traces", "ui-frames", "mobile_snapshot_cache",
    ]

    static let stores: [String] = DeskStore.journalBackupRelativePaths + [
        MemoryStorage.databaseRelativePath, "memory/memory.sqlite-wal", "memory/memory.sqlite-shm", "memory/memory.sqlite-journal",
        "chat/sessions.json", "chat/messages", "chat/archive/sessions.jsonl", "chat/archive/messages", MacChatFiles.held, "clock/times.json",
        "cognition/cognition.sqlite", "experiences/experiences.sqlite", "life-id", CopyHistory.filename, NextLife.marker,
    ]

    static func leadsToStore(_ path: String) -> Bool {
        let place = path.lowercased()
        return stores.contains { NativeAgentWorkspaceRoot.relativePath($0, under: place) != nil }
    }

    private static func listed(_ path: String, in list: Set<String>) -> Bool {
        var part = path[...]
        while !part.isEmpty {
            if list.contains(String(part)) { return true }
            guard let slash = part.lastIndex(of: "/") else { return false }
            part = part[..<slash]
        }
        return false
    }

    static func standing(of path: String) -> Standing {
        if path.hasPrefix(MacChatFiles.held + "/.") { return .rebuilt }
        if listed(path, in: derived) { return .rebuilt }
        if listed(path, in: thisMac) || inKeyStore(path) { return .stays }
        return namesKey(path) ? .looksLikeKey : .held
    }

    static func canBeMadeAgain(_ folder: String, holding names: Set<String>) -> Bool {
        madeAgain.contains(folder) || (names.contains("pyvenv.cfg") ? names.isSubset(of: environment) : names.contains("CACHEDIR.TAG"))
    }

    static func isHeld(_ path: String) -> Bool { standing(of: path) == .held }

    static func isKey(_ path: String) -> Bool { inKeyStore(path) || namesKey(path) }

    static func mayStayBehind(_ path: String) -> Bool { listed(path, in: logs) }

    static func isCovered(_ path: String, by scopes: [String]) -> Bool {
        let desk = DeskStore.journalBackupRelativePaths
        return scopes.contains { NativeAgentWorkspaceRoot.relativePath(path, under: $0) != nil }
            || (desk.contains(path) && scopes.contains(where: desk.contains))
    }

    private static func inKeyStore(_ path: String) -> Bool {
        listed(path, in: keyStores)
            || (NativeAgentWorkspaceRoot.relativePath(path, under: "providers").map { !$0.isEmpty } == true && !providerFiles.contains(path))
    }

    private static func namesKey(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return ["auth.json", "oauth_app.json", "macctl_bridge.json", "browser_ipc.json"].contains(name)
            || ["token", "secret", "credential", "signing_key"].contains { name.contains($0) }
            || ["p8", "pem", "key", "p12", "pfx"].contains((name as NSString).pathExtension)
            || ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains { name.hasPrefix($0) }
            || ["/config/config.json", "/telegram/config.json", "/mcp/servers.json", "/agents/peers.json"].contains { ("/" + path).hasSuffix($0) }
    }
}
