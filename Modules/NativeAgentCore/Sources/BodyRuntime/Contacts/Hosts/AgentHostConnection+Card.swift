import NativeAgentShared
import ProviderRouting
import Foundation
import NativeAgentCore
import Security
import PersistenceCore
import SenseCore
// Blueprint: | `AgentHostConnection+Card.swift` | Describe proposed host settings and recognize the Claude inbound disclosure on an approval card. |

extension AgentHostConnection {
    public static func cardText(_ proposal: Proposal, appName: String, agentName: String = "this agent") -> String {
        let row = proposal.row
        if row.format == .shellEnvironment {
            return """
            Connect \(row.displayName) to \(appName)?
            I'll create this contact's own messaging key and a private (0600) environment file at \(row.expandedConfigPath). No ChatGPT settings \
            are edited.
            Dot can message me through this Mac's installed nativeagent-link command and use reply with both IDs to read my answer. \
            I can message Dot in its current ChatGPT conversation after checking the running app and conversation.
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
    static let claudeInboundUnavailable = "The Claude Code recipe needs a valid messagingPermissionsPath to turn on crossSessionInbound."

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

    static func claudeInboundPath(_ row: AgentHostRow) -> String? {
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
}
