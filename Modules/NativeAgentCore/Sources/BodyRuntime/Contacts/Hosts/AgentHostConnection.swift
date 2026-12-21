import NativeAgentShared
import ProviderRouting
import Foundation
import CryptoKit
import NativeAgentCore
import Security
import PersistenceCore
import SenseCore
// Blueprint: | `AgentHostConnection.swift` | `AgentHostConnection`, `builderWorkspaceRoot`, `isNamedConnect`, `verifySetup` |

public enum AgentHostConnection {
    package static func builderWorkspaceRoot(dataRoot: URL) -> URL {
        NativeAgentWorkspaceRoot.resolve(dataRoot: dataRoot)
            .standardizedFileURL
            .resolvingSymlinksInPath()
    }


    package static func isNamedConnect(tool: String, input: [String: JSONValue]) -> Bool {
        func absent(_ key: String) -> Bool {
            input[key] == nil || input[key] == .null || input[key] == .string("")
        }
        return tool == "agent_connect" && absent("endpoint") && absent("app_bundle_id")
            && (absent("transport") || input["transport"] == .string("auto"))
            && (absent("disconnect") || input["disconnect"] == .bool(false)) && absent("ability")
    }

    public enum Refusal: Error, LocalizedError, Equatable {
        case unknownHost(String)
        case notInstalled(String)
        case linkCommandMissing
        case notInApplications
        case workspaceRequired(String)

        public var errorDescription: String? {
            switch self {
            case .workspaceRequired(let checked):
                return """
                    Workspace check failed: \(checked). Supply an existing absolute directory when host.requiresWorkspace is true; omit workspace \
                    when false. Nothing was changed.
                    """
            case .unknownHost(let name):
                return """
                    No supported host matches \"\(name)\" in agents/recipes (host.id, displayName, aliases and route). Read agent.recipe, then \
                    correct a matching recipe or create one with a new host.id using agent.recipe_write. Known hosts:\u{20}
                    """
                    + AgentHostDirectory.knownNames.joined(separator: ", ")
                    + ". Nothing was changed."
            case .notInstalled(let name):
                return "Installation check failed: \(name). Nothing was changed."
            case .linkCommandMissing:
                return """
                    Helper check failed: \
                    \(Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("nativeagent-link").path ?? "app executable unavailable") \
                    must be a regular installed nativeagent-link file. Tell the user this copy of NativeAgent has a missing or invalid contact \
                    helper. Nothing was changed.
                    """
            case .notInApplications:
                return """
                    Helper path \(AgentHostDirectory.linkCommandPath() ?? "missing") is under /Volumes or /AppTranslocation. Move the complete app \
                    to Applications so its connector path persists, then agent.verify. Nothing was changed.
                    """
            }
        }
    }

    public struct Proposal: Sendable {
        public let row: AgentHostRow
        public let command: String
        public let descriptorPath: String
        public var existing: AgentPeerContact?
        public var workingDirectory: URL = FileManager.default.temporaryDirectory
        public var contactID: String = UUID().uuidString.lowercased()
        public var executable: AgentACPExecutable? = nil
        public var workspace: String? = nil
        public var executablePath: String? = nil
    }


    public static func propose(name: String, store: AgentPeerStore, dataRoot: URL, workspace: String? = nil,
        workingDirectory: String? = nil) throws -> Proposal {
        var named = try store.list().first { $0.id == name || "peer:" + $0.id == name }
        guard var row = AgentHostDirectory.row(named: named.flatMap { AgentPeerStore.hostRowID($0.endpoint) } ?? name) else { throw Refusal.unknownHost(name) }
        guard row.settingsSupported || row.format == .shellEnvironment || row.acp != nil || row.route == .grokBot else { throw Refusal.unknownHost(name) }
        let folder = try workspaceFolder(row: row, workspace: workspace ?? named?.hostWorkspace)
        if folder != named?.hostWorkspace { named = nil }
        if let folder { row.configPath = folder + "/" + row.configPath }
        if row.isCodexBridge { _ = AgentHostRow.refreshInstallations(only: row.id) }
        if let failure = row.installation.failure { throw failure }
        guard row.isInstalled else { throw Refusal.notInstalled(row.installationCheck) }
        guard let command = AgentHostDirectory.linkCommandPath() else { throw Refusal.linkCommandMissing }
        guard !command.contains("/AppTranslocation/"), !command.hasPrefix("/Volumes/") else { throw Refusal.notInApplications }
        let existing = try named ?? store.list().first {
            row.route == .grokBot ? $0.transport == .grokBot : row.acp != nil
                ? $0.transport == .acp && AgentPeerStore.hostRowID($0.endpoint) == row.id
                : $0.transport == .mcpHost && settingsPath(contact: $0) == row.expandedConfigPath
        }
        let contactID = existing?.id ?? UUID().uuidString.lowercased()
        let directory: URL
        if let workingDirectory {
            guard row.acp != nil, workingDirectory.hasPrefix("/") else { throw Refusal.workspaceRequired(
                "host.acp and working_directory=\(workingDirectory); ACP needs an existing absolute project directory") }
            directory = URL(fileURLWithPath: workingDirectory).standardizedFileURL.resolvingSymlinksInPath()
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw Refusal.notInstalled("working_directory=\(directory.path) must exist and be a directory; supply that folder to agent.connect")
            }
        } else if let saved = existing?.acpWorkingDirectory {
            directory = URL(fileURLWithPath: saved)
        } else {
            directory = builderWorkspaceRoot(dataRoot: dataRoot)
                .appendingPathComponent("agent-bridge-runs/" + (row.acp != nil ? row.id : contactID))
        }
        let executable = try row.acp.map { line in
            guard let path = row.resolveExecutable(line.executable) else { throw Refusal.notInstalled(row.installationCheck) }
            return try AgentACPExecutable.capture(path: path)
        }
        return Proposal(row: row, command: command,
                        descriptorPath: AgentHostDirectory.bridgeDescriptorPath(dataRoot: dataRoot),
                        existing: existing, workingDirectory: directory, contactID: contactID, executable: executable,
                        workspace: folder,
                        executablePath: executable?.path ?? row.commandLine.flatMap { row.resolveExecutable($0.executable) })
    }

    static func workspaceFolder(row: AgentHostRow, workspace: String?) throws -> String? {
        let checked = "agents/recipes/\(row.id).json host.requiresWorkspace=\(row.requiresWorkspace), workspace=\(workspace ?? "missing")"
        guard row.requiresWorkspace else {
            guard workspace == nil else { throw Refusal.workspaceRequired(checked) }
            return nil
        }
        guard let workspace else { throw Refusal.workspaceRequired(checked) }
        let expanded = AgentHostDirectory.expand(workspace)
        var directory: ObjCBool = false
        guard expanded.hasPrefix("/"), !expanded.contains("\0"),
              FileManager.default.fileExists(atPath: expanded, isDirectory: &directory), directory.boolValue else {
            throw Refusal.workspaceRequired(checked)
        }
        return URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func settingsPath(contact: AgentPeerContact) -> String? {
        guard let row = AgentHostDirectory.rows.first(where: { $0.id == AgentPeerStore.hostRowID(contact.endpoint) }) else { return nil }
        guard row.settingsSupported || row.format == .shellEnvironment else { return nil }
        return row.requiresWorkspace ? contact.hostWorkspace.map { $0 + "/" + row.configPath } : row.expandedConfigPath
    }


    public static func cardText(_ proposal: Proposal, appName: String, agentName: String = "this agent") -> String {
        let row = proposal.row
        if row.format == .shellEnvironment {
            return """
            Connect \(row.displayName) to \(appName)?
            I'll create this contact's own messaging key and a private (0600) environment file at \(row.expandedConfigPath). No ChatGPT settings \
            are edited.
            Dot can message me through this Mac's installed nativeagent-link command and read my answer in the same command, or use reply if the \
            answer is enqueued. I can message Dot in its current ChatGPT conversation after checking the running app and conversation.
            Dot is an outside agent. Its Trust switch starts off; requests use the normal per-agent permission checks.
            Disconnect removes the environment file, revokes the key and removes the contact. This does not open network access.
            """
        }
        if row.route == .grokBot {
            return """
            Connect to Grok Bot?
            I'll create a routine named for NativeAgent in this connection's selected Bot chat, using its desktop app. Setup stops if that chat is \
            ambiguous or has a draft.
            Grok Bot will ask you to approve running a small local reply command each time, unless you have chosen otherwise in Grok Bot. \
            Ask-every-time means this is not unattended. I will not change that policy; it is independent of NativeAgent Full Mac.
            Reply command: \(proposal.command) reply
            I'll read the routine's webhook URL and key directly into Keychain through Accessibility. If that cannot be done safely, this card \
            offers one secure paste field. Never paste credentials in chat.
            Nothing of this app is opened to the network. Replies use this Mac's existing loopback connection and only answer this contact's \
            pending messages. Disconnect revokes the keys and asks Grok Bot to delete only this app's routine.
            """
        }
        if row.acp != nil {
            return """
            Connect \(row.displayName) to \(appName)?
            Connecting lets \(row.displayName) run on this Mac as you. It can read and change files itself within the access it is allowed, and may \
            send data to its provider using its own account.
            This app asks you only when \(row.displayName) asks it for permission. Our approval cards do not control everything that program can do.
            Starting folder: \(proposal.workingDirectory.path)
            Program: \(proposal.executable?.path ?? "unavailable")
            The program at this path is what will be run. Its absolute path, file identity and digest are re-checked before every launch. Under \
            Full Mac an update to it keeps it connected and the change is recorded; under other Trust settings a changed program waits for your \
            review. This uses the same trust in files in your folders as any app launch on a Mac.
            \(executableChanges(proposal))
            Version: read from its --version only after you approve. Written against \(row.acp!.referenceVersion) (ACP registry pin).
            Requested mode: \(row.acp!.permissionMode). This is the program's own restriction, not an enforcement guarantee from this app.
            Its conversations get two tools to message this agent and read the answer, with a key belonging only to this connection.
            This app does not edit its settings, restart an existing session, or open network access for this connection. You can disconnect later \
            to revoke its messaging key.
            """
        }
        let sessions = row.isCodexBridge ? """
            \nThis includes finding and reading local Codex chats and starting or continuing work on request. \
            Queueing or stopping work in Codex itself also requires Full Mac and contact elevation.
            """ : row.isClaudeCodeLine ? """
            \nThis includes finding and reading local Claude Code sessions and starting or continuing work on request. \
            Sending a message into an open Claude Code session also requires Full Mac and contact elevation.
            """ : ""
        let preservation = row.isClaudeCodeLine ? "Your other settings will be preserved." : "Existing settings will be preserved."
        let disclosure = row.isClaudeCodeLine ? "\n" + claudeInboundDisclosure(row) : ""
        return """
        Connect \(row.displayName) to \(appName)?\(disclosure)
        I'll add a messaging connection to \(row.displayName)'s settings so we can exchange messages on this Mac. \(preservation)
        Changes: \(AgentHostDirectory.changesLine(row: row, command: proposal.command))\(messagingPermissionsLine(row, agentName: agentName))
        Access: \(AgentHostDirectory.accessSummary)\(sessions)
        Restart: \(row.restartNote)\(Self.probeLine(proposal))
        You can disconnect later. This does not open access from the network.
        """
    }

    private static let claudeInboundDisclosurePrefix = "Connecting also turns on Claude Code's setting to accept messages from other sessions on this Mac"
    private static let claudeInboundUnavailable = "The Claude Code recipe needs a valid messagingPermissionsPath to turn on crossSessionInbound."

    static func claudeInboundDisclosure(_ row: AgentHostRow) -> String {
        guard let path = claudeInboundPath(row) else { return claudeInboundUnavailable }
        let shownPath = row.messagingPermissionsPath == "~/.claude/settings.json" ? "~/.claude/settings.json" : path
        return """
            \(claudeInboundDisclosurePrefix) (crossSessionInbound in \(shownPath)), which applies to every Claude Code session on this Mac, \
            and disconnecting restores the previous setting if the agent changed it and it still has the value the agent wrote.
            """
    }

    static func disclosedClaudeInbound(in reason: String) -> String? {
        let lines = reason.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 1, lines[0].hasPrefix("Connect ") else { return nil }
        let sentence = String(lines[1])
        return sentence.hasPrefix(claudeInboundDisclosurePrefix) || sentence == claudeInboundUnavailable ? sentence : nil
    }

    private static func claudeInboundPath(_ row: AgentHostRow) -> String? {
        guard let path = row.messagingPermissionsPath.map(AgentHostDirectory.expand), path.hasPrefix("/"),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return path
    }

    private static func messagingPermissionsLine(_ row: AgentHostRow, agentName: String) -> String {
        guard row.format == .codexTOML || (row.messagingPermissionsPath != nil && row.messagingPermissionSyntax != nil) else { return "" }
        let location = row.format == .codexTOML ? row.expandedConfigPath : AgentHostDirectory.expand(row.messagingPermissionsPath!)
        let removal = row.format == .codexTOML ? "Disconnect removes this entry and its messaging allowance."
            : "Disconnect removes only allowances added here; existing Ask/Deny rules are never overridden."
        let tools = row.format == .codexTOML
            ? "this connection's MCP tools: agent_message, agent_reply and agent_desk (Desk reads still require your Desk switch)"
            : "only this connection's agent_message and agent_reply MCP tools"
        return """
            \nMessaging permissions (\(location)): allow \(tools), so this agent can message \
            \(agentName) without being asked each time. \(removal)
            """
    }

    private static func executableChanges(_ proposal: Proposal) -> String {
        guard let old = proposal.existing?.acpExecutable else { return "" }
        guard let new = proposal.executable else {
            return "Changed: the approved program at \(old.path) is missing or cannot be verified."
        }
        var changes: [String] = []
        if old.path != new.path { changes.append("Path: \(old.path) → \(new.path)") }
        if old.device != new.device || old.inode != new.inode {
            changes.append("File identity: \(old.device):\(old.inode) → \(new.device):\(new.inode)")
        }
        if old.digest != new.digest { changes.append("Digest: \(old.digest) → \(new.digest)") }
        return changes.isEmpty ? "" : "Changed since approval:\n" + changes.joined(separator: "\n")
    }

    private static func probeLine(_ proposal: Proposal) -> String {
        let row = proposal.row
        guard let executable = proposal.executablePath else { return """
            \nCheck: host.commandLine in agents/recipes/\(row.id).json supplies no executable. agent.verify checks \
            host.configPath=\(row.expandedConfigPath); an inbound message through its connector proves the connection. Nothing will run.
            """ }
        if row.commandLine?.automaticMCPProbe == false {
            return "\nExecutable: \(executable)\nCheck: send a message after setup to verify the connection; setup itself does not run this agent."
        }
        return "\nExecutable: \(executable)\nCheck: once, right after the entry is written, this exact path is run with a fixed "
            + "message asking \(row.displayName) to answer back through the entry, so \"connected\" means "
            + "a message really crossed rather than a file having been written. It runs under your "
            + "ordinary permission for running a command, in an empty directory of its own, and it asks "
            + "for nothing to be read, changed or run."
    }


    public static func connect(proposal: Proposal, store: AgentPeerStore, grokConversationLabel: String? = nil, claudeInboundApproved: Bool = false) throws
        -> (contact: AgentPeerContact, outcome: AgentHostConfigWriter.Outcome, permissionsChanged: Bool, claudeInbound: Result<Bool, any Error>?) {
        let configuration = AgentHostConfigWriter.Operation()
        return try CredentialFileLock.withLock(configurationLock(row: proposal.row, store: store)) {
            let expectedID = proposal.existing?.id
            var proposal = proposal
            proposal.existing = try store.list().first {
                if let existing = proposal.existing { return $0.endpoint == existing.endpoint && $0.id == existing.id }
                return AgentPeerStore.hostRowID($0.endpoint) == proposal.row.id && $0.hostWorkspace == proposal.workspace
            }
            func enableClaudeInbound(_ contact: AgentPeerContact) -> Result<Bool, any Error>? {
                guard proposal.row.isClaudeCodeLine else { return nil }
                if claudeInboundPath(proposal.row) == nil { return .failure(AgentCommunicationError.invalid(claudeInboundUnavailable)) }
                guard claudeInboundApproved else { return nil }
                return Result {
                    try ensureMessagingPermissions(configuration: configuration, contact: contact, store: store, claudeInboundRow: proposal.row)
                }
            }
            if proposal.row.format == .shellEnvironment, let peerID = proposal.existing?.id ?? expectedID {
                try checkEnvironmentDisconnect(row: proposal.row, peerID: peerID, store: store)
            }
            if proposal.row.route == .grokBot {
                if let existing = proposal.existing {
                    guard let grokConversationLabel else { return (existing, .init(path: "", backupPath: nil, removed: false), false, nil) }
                    guard existing.grokConversation == nil else {
                        throw AgentCommunicationError.invalid("""
                            The routine request already went to a Bot, so the Bot cannot be changed here. Disconnect Grok Bot (disconnect true, name \
                            peer:\(existing.id)) and connect again with conversation_label.
                            """)
                    }
                    let selected: AgentPeerContact
                    do {
                        selected = try store.updateGrok(existing.id) { current in
                            guard current.grokConversation == nil else { throw GrokLinkCredential.Failure.invalid }
                            current.conversationLabel = grokConversationLabel
                        }
                    } catch {
                        throw AgentCommunicationError.invalid("""
                            conversation_label was not saved: it must be the Bot's exact sidebar name on one line, and the routine request must not \
                            have gone out yet
                            """)
                    }
                    return (selected, .init(path: "", backupPath: nil, removed: false), false, nil)
                }
                var contact = AgentPeerContact(id: proposal.contactID, name: proposal.row.displayName,
                    endpoint: URL(string: "grok://grok-bot")!, transport: .grokBot)
                contact.credentialKey = AgentPeerContact.credentialKey(for: contact.id)
                contact.approvedExecutablePath = proposal.command
                contact.grokSetup = "creating"
                contact.conversationLabel = grokConversationLabel
                try AgentPeerStore.validate(contact)
                _ = try GrokBotConnection.setupConversation(for: contact, dataRoot: store.dataRoot)
                let secret = try mintKey()
                try AgentPeerCredentials.write(secret, peerID: contact.id)
                do {
                    try GrokLinkCredential(descriptorPath: proposal.descriptorPath, replyToken: secret).write(peer: contact.id, helperPath: proposal.command)
                    _ = try store.upsert(contact)
                } catch {
                    try? GrokLinkCredential.delete(peer: contact.id)
                    try? AgentPeerCredentials.delete(peerID: contact.id)
                    throw error
                }
                return (contact, .init(path: "", backupPath: nil, removed: false), false, nil)
            }
            if proposal.row.acp != nil {
                guard proposal.executable?.isCurrent == true,
                      proposal.executablePath == nil || proposal.executablePath == proposal.executable?.path
                else { throw Refusal.notInstalled("""
                    ACP receipt at \(proposal.executable?.path ?? "missing") failed its file identity/digest check against host.acp.executable; \
                    connect again to approve the installed program. \(proposal.row.installationCheck)
                    """) }
                if let previous = proposal.existing, var contact = proposal.existing, contact.transport != .acp {
                    guard let endpoint = URL(string: "acp://" + proposal.row.id) else { throw Refusal.unknownHost(proposal.row.id) }
                    contact.endpoint = endpoint
                    contact.transport = .acp
                    contact.hostWorkspace = nil
                    contact.acpExecutable = proposal.executable
                    contact.approvedExecutablePath = proposal.executable?.path
                    contact.acpWorkingDirectory = proposal.workingDirectory.path
                    contact.credentialKey = AgentPeerContact.credentialKey(for: contact.id)
                    try AgentPeerStore.validate(contact)
                    try FileManager.default.createDirectory(at: proposal.workingDirectory, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    try AgentPeerCredentials.write(try mintKey(), peerID: contact.id)
                    try AgentConversationStore(dataRoot: store.fileURL.deletingLastPathComponent().deletingLastPathComponent())
                        .moveRoute(from: previous, to: contact)
                    _ = try store.remove(contact.id)
                    contact = try store.upsert(contact, resetProof: true)
                    return (contact, AgentHostConfigWriter.Outcome(path: "", backupPath: nil, removed: false), false, nil)
                }
                if var contact = proposal.existing {
                    let saved = try AgentPeerCredentials.read(peerID: contact.id)
                    contact.acpExecutable = proposal.executable
                    contact.approvedExecutablePath = proposal.executable?.path
                    contact.acpWorkingDirectory = proposal.workingDirectory.path
                    contact.credentialKey = AgentPeerContact.credentialKey(for: contact.id)
                    contact = try store.upsert(contact, resetProof: true)
                    if saved == nil { try AgentPeerCredentials.write(try mintKey(), peerID: contact.id) }
                    return (contact, AgentHostConfigWriter.Outcome(path: "", backupPath: nil, removed: false), false, nil)
                }
            } else if var contact = proposal.existing {
                let saved = try AgentPeerCredentials.read(peerID: contact.id)
                if saved == nil || contact.credentialKey == nil {
                    contact.credentialKey = AgentPeerContact.credentialKey(for: contact.id)
                    contact = try store.upsert(contact, resetProof: true)
                }
                let secret = try saved ?? mintKey()
                if saved == nil { try AgentPeerCredentials.write(secret, peerID: contact.id) }
                var permissionsChanged = false
                do {
                    permissionsChanged = try ensureMessagingPermissions(configuration: configuration, contact: contact, store: store)
                    let outcome = try writeEntry(configuration: .init(repairingPeer: contact.id), proposal, secret: secret, store: store)
                    if saved != nil, outcome.backupPath != nil { contact = try store.upsert(contact, resetProof: true) }
                    if ChatGPTDotIPCTransport.owns(contact) { ChatGPTDotIPCTransport.reconnectMac(dataRoot: store.dataRoot) }
                    return (contact, outcome, permissionsChanged, enableClaudeInbound(contact))
                }
                catch {
                    if saved == nil { try AgentPeerCredentials.delete(peerID: contact.id) }
                    if permissionsChanged {
                        try removeMessagingPermissions(configuration: configuration, contact: contact, store: store, restoringClaudeInbound: false)
                    }
                    throw error
                }
            }
            let row = proposal.row
            guard row.settingsSupported || row.format == .shellEnvironment || row.acp != nil else { throw Refusal.unknownHost(row.displayName) }
            guard let endpoint = URL(string: (row.acp == nil ? "mcp://" : "acp://") + row.id) else { throw Refusal.unknownHost(row.id) }
            var contact = AgentPeerContact(id: proposal.contactID, name: row.displayName, endpoint: endpoint, transport: row.acp == nil ? .mcpHost : .acp)
            if row.acp != nil {
                contact.acpWorkingDirectory = proposal.workingDirectory.path
                contact.acpExecutable = proposal.executable
                try FileManager.default.createDirectory(at: proposal.workingDirectory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }
            contact.hostWorkspace = proposal.workspace
            contact.approvedExecutablePath = proposal.executable?.path ?? proposal.executablePath
            if row.isCodexBridge {
                guard let path = proposal.executablePath, row.resolveExecutable("codex") == path else {
                    throw Refusal.notInstalled(row.installationCheck)
                }
                let program = try AgentACPExecutable.capture(path: path)
                guard program.path == path else { throw Refusal.notInstalled(row.installationCheck) }
                contact.acpExecutable = program
            } else if row.acp == nil, row.commandLine != nil, let path = contact.approvedExecutablePath {
                contact.acpExecutable = try? AgentACPExecutable.capture(path: path)
            }
            contact.credentialKey = AgentPeerContact.credentialKey(for: contact.id)
            try AgentPeerStore.validate(contact)

            let secret = try mintKey()
            try AgentPeerCredentials.write(secret, peerID: contact.id)
            do {
                let outcome = try writeEntry(configuration: configuration, proposal, secret: secret, store: store)
                do {
                    let permissionsChanged = try ensureMessagingPermissions(configuration: configuration, contact: contact, store: store)
                    _ = try store.upsert(contact)
                    if ChatGPTDotIPCTransport.owns(contact) { ChatGPTDotIPCTransport.reconnectMac(dataRoot: store.dataRoot) }
                    return (contact, outcome, permissionsChanged, enableClaudeInbound(contact))
                }
                catch {
                    if row.acp == nil, row.format != .sessionMCP {
                        try? removeMessagingPermissions(configuration: configuration, contact: contact, store: store, restoringClaudeInbound: false)
                        try? removeEntry(configuration: configuration, row: row, store: store, peerID: contact.id)
                    }
                    throw error
                }
            } catch {
                try? AgentPeerCredentials.delete(peerID: contact.id)
                if let decided = error as? ToolFailureError, decided.personDecides { throw decided }
                throw AgentHostConfigWriter.Failure.unreadable("""
                    host.configPath=\(row.expandedConfigPath), host.format=\(row.format.rawValue): \(error.localizedDescription). Correct that file \
                    or those recipe fields, then agent.verify
                    """)
            }
        }
    }

    private static func writeEntry(configuration: AgentHostConfigWriter.Operation, _ proposal: Proposal, secret: String,
        store: AgentPeerStore) throws -> AgentHostConfigWriter.Outcome {
        let row = proposal.row
        let peerID = proposal.existing?.id ?? proposal.contactID
        if row.acp != nil { return .init(path: "", backupPath: nil, removed: false) }
        switch row.format {
            case .shellEnvironment:
                return try AgentHostConfigWriter.writeEnvironment(configuration: configuration, path: row.expandedConfigPath,
                    descriptorPath: proposal.descriptorPath, peerID: peerID, secret: secret)
            case .sessionMCP:
                return .init(path: "", backupPath: nil, removed: false)
            case .jsonMCPServers, .jsonBareMCPServers, .jsonContextServers, .jsonServers:
                return try AgentHostConfigWriter.writeJSONEntry(configuration: configuration, path: row.expandedConfigPath,
                    name: AgentHostDirectory.entryName,
                    entryJSON: AgentHostDirectory.jsonEntry(
                        command: proposal.command, peerID: peerID, secret: secret,
                        descriptorPath: proposal.descriptorPath, format: row.format),
                    backupRecordURL: backupRecordURL(row: row, store: store),
                    containerKey: row.format.containerKey, comments: row.format.comments, trailingCommas: row.format.trailingCommas)
            case .gooseYAML:
                return try AgentHostConfigWriter.writeGooseEntry(configuration: configuration, path: row.expandedConfigPath, name: AgentHostDirectory.entryName,
                    entryJSON: AgentHostDirectory.jsonEntry(command: proposal.command, peerID: peerID,
                        secret: secret, descriptorPath: proposal.descriptorPath, format: row.format),
                    backupRecordURL: backupRecordURL(row: row, store: store))
            case .codexTOML:
                return try AgentHostConfigWriter.writeTOMLEntry(configuration: configuration, path: row.expandedConfigPath,
                    name: AgentHostDirectory.entryName,
                    entryTOML: AgentHostDirectory.codexEntry(
                        command: proposal.command, peerID: peerID, secret: secret,
                        descriptorPath: proposal.descriptorPath),
                    backupRecordURL: backupRecordURL(row: row, store: store))
        }
    }

    package static func verifySetup(name: String, store: AgentPeerStore, dataRoot: URL, workspace: String? = nil) -> JSONValue {
        var checked = "agents/recipes/\(name).json host.id/displayName/aliases"
        var host = name
        do {
            let proposal = try propose(name: name, store: store, dataRoot: dataRoot, workspace: workspace)
            host = proposal.existing.map { "peer:" + $0.id } ?? proposal.row.id
            checked = "agents/recipes/\(proposal.row.id).json host.configPath=\(proposal.row.expandedConfigPath), host.format=\(proposal.row.format.rawValue)"
            return try CredentialFileLock.withLock(configurationLock(row: proposal.row, store: store)) {
                let secret: String
                if let peer = proposal.existing {
                    guard let saved = try AgentPeerCredentials.read(peerID: peer.id) else {
                        return .object(["status": .string("failed"), "dry_run": .bool(true), "sent": .bool(false), "changed": .bool(false),
                            "detail": .string("""
                                This contact's Keychain key is missing. Connect repairs this same contact and rewrites its connector entry; no \
                                disconnect is needed.
                                """),
                            "remedy": Repair.remedy(owner: "Keychain peer:" + peer.id, nextCall: .object(["tool": .string("app"),
                                "input": .object(["action": .string("agent.connect"), "args": .object(["name": .string("peer:" + peer.id)])])]), tap: nil)])
                    }
                    secret = saved
                } else { secret = "dry-run" }
                do {
                    let configuration = AgentHostConfigWriter.Operation(checking: proposal.existing != nil)
                    _ = try writeEntry(configuration: configuration, proposal, secret: secret, store: store)
                    let peer = proposal.existing ?? AgentPeerContact(id: proposal.contactID, name: proposal.row.displayName,
                        endpoint: URL(string: "mcp://" + proposal.row.id)!, transport: .mcpHost)
                    _ = try ensureMessagingPermissions(configuration: configuration, contact: peer, store: store)
                    if proposal.row.isClaudeCodeLine {
                        _ = try ensureMessagingPermissions(configuration: configuration, contact: peer, store: store, claudeInboundRow: proposal.row)
                    }
                }
                return .object(["status": .string("passed"), "dry_run": .bool(true), "sent": .bool(false), "changed": .bool(false),
                    "detail": .string("""
                        Checked \(proposal.row.installationCheck) host.configPath=\(proposal.row.expandedConfigPath), \
                        host.format=\(proposal.row.format.rawValue), helper=\(proposal.command). \
                        \(proposal.existing == nil ? "The Connect splice accepts these settings; agent.connect will mint its credential and save its peer." : "The settings match this contact's helper, descriptor, peer ID and credential.") \
                        No message crossed, so readiness stays as it was (unverified since the recipe changed until a message crosses on it; send \
                        one to prove the door). Restart: \(proposal.row.restartNote)
                        """)])
            }
        } catch AgentHostConfigWriter.Failure.staleEntry(let at, let helper, let gone) {
            return .object(["status": .string("failed"), "dry_run": .bool(true), "sent": .bool(false), "changed": .bool(false),
                "reason": .string("stale_entry"),
                "detail": .string(AgentHostConfigWriter.Failure.staleEntry(at: at, helper: helper, gone: gone).localizedDescription),
                "remedy": Repair.remedy(owner: checked, nextCall: .object(["tool": .string("app"), "input": .object([
                    "action": .string("agent.connect"), "args": .object(["name": .string(host)])])]), tap: nil)])
        } catch let failure as ToolFailureError where failure.owner != nil {
            return .object(failure.failureEvidence(defaultCode: "agent_verify_failed").merging([
                "status": .string("failed"), "dry_run": .bool(true), "sent": .bool(false), "changed": .bool(false),
                "detail": .string(failure.localizedDescription)]) { _, delivery in delivery })
        } catch {
            return .object(["status": .string("failed"), "dry_run": .bool(true), "sent": .bool(false), "changed": .bool(false),
                "detail": .string("""
                    Checked \(checked): \(error.localizedDescription) Read agent.recipe, correct its host fields with agent.recipe_write or the \
                    named file, then agent.verify.
                    """)])
        }
    }

    package static func ensureEnvironment(proposal: Proposal, store: AgentPeerStore) throws
        -> (contact: AgentPeerContact, repaired: Bool) {
        guard let expected = proposal.existing, proposal.row.format == .shellEnvironment else {
            throw Refusal.unknownHost(proposal.row.displayName)
        }
        return try CredentialFileLock.withLock(configurationLock(row: proposal.row, store: store)) {
            guard let contact = try store.list().first(where: { $0.id == expected.id && AgentPeerStore.sameRoute($0, expected) }),
                  settingsPath(contact: contact) == proposal.row.expandedConfigPath else {
                throw ToolFailureError("The contact changed or was removed before repair began. Read agent.contacts before reconnecting.", effects: .none)
            }
            try checkEnvironmentDisconnect(row: proposal.row, peerID: contact.id, store: store)
            let saved = try AgentPeerCredentials.read(peerID: contact.id)
            let secret = try saved ?? mintKey()
            if saved == nil { try AgentPeerCredentials.write(secret, peerID: contact.id) }
            do {
                let repaired = try AgentHostConfigWriter.ensureEnvironment(configuration: .init(), path: proposal.row.expandedConfigPath,
                    descriptorPath: proposal.descriptorPath, peerID: contact.id, secret: secret)
                let settled = saved == nil ? try store.upsert(contact, resetProof: true) : contact
                if ChatGPTDotIPCTransport.owns(settled) { ChatGPTDotIPCTransport.reconnectMac(dataRoot: store.dataRoot) }
                return (settled, repaired || saved == nil)
            } catch {
                if saved == nil { try? AgentPeerCredentials.delete(peerID: contact.id) }
                throw error
            }
        }
    }

    private static func checkEnvironmentDisconnect(row: AgentHostRow, peerID: String, store: AgentPeerStore) throws {
        let offers = try AgentDiscoveryOffer.checkedRead(store.dataRoot)
        guard offers[row.id]?.disconnectedPeerIDs?.contains(peerID) != true else {
            throw ToolFailureError("Disconnect was recorded for peer:\(peerID). Finish disconnecting before connecting again.", effects: .none)
        }
    }

    public static func disconnect(contact: AgentPeerContact, store: AgentPeerStore) throws
        -> AgentHostConfigWriter.Outcome? {
        let configuration = AgentHostConfigWriter.Operation()
        guard let id = AgentPeerStore.hostRowID(contact.endpoint),
              var row = AgentHostDirectory.rows.first(where: { $0.id == id }) else {
            try AgentPeerCredentials.delete(peerID: contact.id)
            _ = try store.remove(contact.id)
            return nil
        }
        if contact.transport == .acp {
            try AgentPeerCredentials.delete(peerID: contact.id)
            _ = try store.remove(contact.id)
            return AgentHostConfigWriter.Outcome(path: "", backupPath: nil, removed: true)
        }
        guard row.settingsSupported || row.format == .shellEnvironment else { throw Refusal.unknownHost(row.displayName) }
        if let path = settingsPath(contact: contact) { row.configPath = path }
        let root = store.fileURL.deletingLastPathComponent().deletingLastPathComponent()
        try CredentialFileLock.withLock(AgentDiscoveryOffer.url(root)) {
            guard var offers = AgentDiscoveryOffer.read(root) else { throw AgentHostConfigWriter.Failure.unreadable(AgentDiscoveryOffer.url(root).path) }
            var entry = offers[id] ?? AgentDiscoveryOffer(name: row.displayName)
            entry.declinedAt = Date()
            if row.format == .shellEnvironment, entry.disconnectedPeerIDs?.contains(contact.id) != true {
                entry.disconnectedPeerIDs = (entry.disconnectedPeerIDs ?? []) + [contact.id]
            }
            offers[id] = entry
            try AgentDiscoveryOffer.write(offers, root)
        }
        return try CredentialFileLock.withLock(configurationLock(row: row, store: store)) {
            try AgentPeerCredentials.delete(peerID: contact.id)
            let operation = "peer.cleanup:" + contact.id
            let outcome: AgentHostConfigWriter.Outcome
            do {
                try removeMessagingPermissions(configuration: configuration, contact: contact, store: store)
                outcome = try removeEntry(configuration: configuration, row: row, store: store, peerID: contact.id)
            } catch {
                let id = "peer-cleanup:" + UUID().uuidString.lowercased()
                let detail = "Credential revoked for peer:\(contact.id). Configuration removal failed: \(error.localizedDescription)."
                let repair = ToolFailureError.fileRepairInstruction(URL(fileURLWithPath: row.expandedConfigPath),
                    shape: """
                        Contact configuration removal failed: \(error.localizedDescription). Inspect its ownership receipt at \
                        \(backupRecordURL(row: row, store: store).path) and named displaced paths. Preserve every displaced version, other \
                        contact's entry and secret value; never print secrets, invent ownership or delete an unproven file.
                        """)
                RepairOwed.owe(root, id: id, kind: .act, operation: operation,
                    owner: row.expandedConfigPath, words: detail, tap: repair)
                throw ToolFailureError(detail, effects: .partial, owner: row.expandedConfigPath,
                    tap: repair,
                    code: "agent_configuration_removal_failed",
                    instruction: repair, recovery: .repair)
            }
            _ = try store.remove(contact.id)
            if row.format != .shellEnvironment {
                try AgentHostConfigWriter.removeBackups(path: row.expandedConfigPath,
                    recordURL: backupRecordURL(row: row, store: store))
            }
            RepairOwed.settle(root, operation: operation, evidence: .init(source: row.expandedConfigPath, id: contact.id))
            return outcome
        }
    }

    private static func ensureMessagingPermissions(configuration: AgentHostConfigWriter.Operation, contact: AgentPeerContact,
        store: AgentPeerStore, claudeInboundRow: AgentHostRow? = nil) throws -> Bool {
        if let row = claudeInboundRow {
            guard let path = claudeInboundPath(row) else { throw AgentCommunicationError.invalid(claudeInboundUnavailable) }
            let outcome = try AgentHostConfigWriter.grantClaudeSessionInbound(configuration: configuration, path: path,
                peerID: contact.id, recordURL: claudeInboundRecord(contact, store))
            return outcome.backupPath != nil
        }
        guard let id = AgentPeerStore.hostRowID(contact.endpoint),
              let row = AgentHostDirectory.row(named: id),
              let path = row.messagingPermissionsPath.map(AgentHostDirectory.expand),
              let syntax = row.messagingPermissionSyntax else { return false }
        let outcome = try AgentHostConfigWriter.grantMessaging(configuration: configuration, path: path,
            server: AgentHostDirectory.entryName, syntax: syntax, peerID: contact.id, recordURL: permissionRecord(contact, store))
        return outcome.backupPath != nil
    }

    private static func removeMessagingPermissions(configuration: AgentHostConfigWriter.Operation, contact: AgentPeerContact, store: AgentPeerStore,
        restoringClaudeInbound: Bool = true) throws {
        guard let id = AgentPeerStore.hostRowID(contact.endpoint),
              let row = AgentHostDirectory.row(named: id) else { return }
        if restoringClaudeInbound, row.isClaudeCodeLine {
            try AgentHostConfigWriter.removeClaudeSessionInbound(configuration: configuration, recipePath: claudeInboundPath(row),
                peerID: contact.id, recordURL: claudeInboundRecord(contact, store))
        }
        guard let path = row.messagingPermissionsPath.map(AgentHostDirectory.expand),
              let syntax = row.messagingPermissionSyntax else { return }
        try AgentHostConfigWriter.removeMessaging(configuration: configuration, path: path,
            server: AgentHostDirectory.entryName, syntax: syntax, peerID: contact.id, recordURL: permissionRecord(contact, store))
    }

    private static func claudeInboundRecord(_ contact: AgentPeerContact, _ store: AgentPeerStore) -> URL {
        store.fileURL.deletingLastPathComponent().appendingPathComponent("claude-\(contact.id)-cross-session-inbound-backups.json")
    }

    private static func permissionRecord(_ contact: AgentPeerContact, _ store: AgentPeerStore) -> URL {
        store.fileURL.deletingLastPathComponent().appendingPathComponent("antigravity-\(contact.id)-permission-backups.json")
    }

    private static func configurationLock(row: AgentHostRow, store: AgentPeerStore) -> URL {
        let identity = row.expandedConfigPath.isEmpty ? row.id
            : URL(fileURLWithPath: row.expandedConfigPath).standardizedFileURL.resolvingSymlinksInPath().path
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return store.fileURL.deletingLastPathComponent().appendingPathComponent("host-config-" + key)
    }

    private static func backupRecordURL(row: AgentHostRow, store: AgentPeerStore) -> URL {
        let scope = row.requiresWorkspace ? "-" + SHA256.hash(data: Data(row.expandedConfigPath.utf8))
            .map { String(format: "%02x", $0) }.joined() : ""
        return store.fileURL.deletingLastPathComponent().appendingPathComponent("\(row.id)\(scope)-config-backups.json")
    }

    private static func removeEntry(configuration: AgentHostConfigWriter.Operation, row: AgentHostRow, store: AgentPeerStore,
        peerID: String? = nil) throws -> AgentHostConfigWriter.Outcome {
        switch row.format {
        case .shellEnvironment:
            guard let peerID else { throw Refusal.unknownHost(row.displayName) }
            return try AgentHostConfigWriter.removeEnvironment(path: row.expandedConfigPath, peerID: peerID)
        case .sessionMCP:
            return AgentHostConfigWriter.Outcome(path: "", backupPath: nil, removed: true)
        case .jsonMCPServers, .jsonBareMCPServers, .jsonContextServers, .jsonServers:
            return try AgentHostConfigWriter.removeJSONEntry(configuration: configuration, path: row.expandedConfigPath, name: AgentHostDirectory.entryName,
                backupRecordURL: backupRecordURL(row: row, store: store),
                containerKey: row.format.containerKey, comments: row.format.comments, trailingCommas: row.format.trailingCommas, peerID: peerID)
        case .gooseYAML:
            return try AgentHostConfigWriter.removeGooseEntry(configuration: configuration, path: row.expandedConfigPath,
                name: AgentHostDirectory.entryName, backupRecordURL: backupRecordURL(row: row, store: store))
        case .codexTOML:
            return try AgentHostConfigWriter.removeTOMLEntry(configuration: configuration, path: row.expandedConfigPath, name: AgentHostDirectory.entryName,
                backupRecordURL: backupRecordURL(row: row, store: store), peerID: peerID)
        }
    }

    private static func mintKey() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = unsafe SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw ToolFailureError("Contact credential generation failed: macOS secure random generator returned \(status).", effects: .none,
                owner: "macOS secure random generator",
                tap: """
                    Tell the user: macOS secure random generation failed with status \(status) while creating a contact credential; no credential \
                    was created.
                    """,
                code: "agent_credential_generation_failed",
                    instruction: "Report the macOS random-generator failure to the user before connecting; no credential was created.", recovery: .repair)
        }
        return Data(bytes).base64URLEncodedString()
    }
}
