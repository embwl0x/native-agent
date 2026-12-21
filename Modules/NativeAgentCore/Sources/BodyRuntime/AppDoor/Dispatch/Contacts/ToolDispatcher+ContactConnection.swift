import SenseCore
import Synchronization
import AppKit
import Foundation
import NativeAgentShared
import DeskCore
import MacNerves
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import MindCore
// Blueprint: | `ToolDispatcher+ContactConnection.swift` | Read one checked peer snapshot; preserve committed setup evidence. |
extension ToolDispatcher {
    static func checkedPeerSnapshot(_ id: String, store: AgentPeerStore) throws
        -> (contact: AgentPeerContact, peers: [AgentPeerContact]) {
        let peers = try store.list()
        guard let contact = peers.first(where: { $0.id == id }) else {
            throw ToolFailureError("The saved address book has no row for this contact ID. Read agent.contacts before continuing; nothing was resent.",
                effects: .unknown, owner: store.fileURL.path,
                nextCall: ToolFailureError.call("app", ["action": .string("agent.contacts")]),
                code: "agent_contact_not_saved", recovery: .inspect)
        }
        return (contact, peers)
    }

    static func checkedPeerReadout(_ id: String, store: AgentPeerStore) -> (contact: JSONValue, fields: [String: JSONValue]) {
        do {
            let snapshot = try checkedPeerSnapshot(id, store: store)
            let credentials = AgentPeerCredentials.credentialReads(snapshot.peers)
            let state = try currentPeerState(snapshot.contact, credentials: credentials)
            let contact = peerProjection(snapshot.contact, credentials: credentials, dot: ChatGPTDotIPCTransport.snapshot(at: store.dataRoot))
            let detail = state == .unavailable ? state.detail : AgentContactHealth.checkIn(snapshot.contact)?.detail ?? state.detail
            return (contact, ["state": .string(state.rawValue), "state_detail": .string(detail), "contact": contact])
        } catch {
            let failure = ChatToolOutcome.failure(error: error)
            let detail = "The saved contact state could not be read: \(error.localizedDescription). The operation's effect evidence is retained independently."
            let contact: JSONValue = .object(["agent": .string("peer:" + id), "state": .string("unavailable"),
                "state_detail": .string(detail), "state_failure": failure])
            return (contact, ["state": .string("unavailable"), "state_detail": .string(detail), "state_failure": failure, "contact": contact])
        }
    }

    static func checkedPeerProjection(_ id: String, store: AgentPeerStore) -> JSONValue {
        checkedPeerReadout(id, store: store).contact
    }
    static func peerFailure(_ failure: ProviderFailure.Report, into envelope: inout [String: JSONValue]) {
        AgentPeerPolicy.peerFailure(failure, into: &envelope)
    }
    func hostConnect(turn: Turn, invocation: ChatToolInvocation, name: String, workspace: String?, executablePath: String?, store: AgentPeerStore,
        surface: String, workingDirectory: String? = nil,
        conversationLabel: String? = nil) async throws -> JSONValue {
        guard conversationLabel == nil || AgentHostDirectory.row(named: name)?.route == .grokBot else {
            throw AgentCommunicationError.invalid("""
                conversation_label by name applies to Grok Bot only; for a desktop app's chat use transport desktop with app_bundle_id
                """)
        }
        if let row = AgentHostDirectory.row(named: name), row.route == .desktopChat {
            guard row.isInstalled, let bundle = row.bundleIDs.first, let endpoint = URL(string: "app://" + bundle) else {
                return .object(["status": .string("not_supported"), "requested": .string(name), "changed": .bool(false),
                                "detail": .string("Installation/bundle check failed: \(row.installationCheck)")])
            }
            let saved = try store.insertDiscovered(AgentPeerContact(name: row.displayName, endpoint: endpoint, transport: .desktopChat))
            return .object(["status": .string("configured"), "contact": Self.checkedPeerProjection(saved.id, store: store),
                "changed": .bool(true), "completed": .bool(false),
                "detail": .string("Saved. Your first message opens a chat of your own in \(row.displayName); agent_read reads its answer.")])
        }
        guard AgentHostDirectory.row(named: name)?.acp != nil || turn.userApprovedHost else {
            throw AgentCommunicationError.invalid("Connecting a named agent requires the user's approval card.")
        }
        guard usesCanonicalBody else {
            throw AgentCommunicationError.invalid("setting another agent up on this Mac is unavailable outside the canonical app")
        }
        let proposal: AgentHostConnection.Proposal
        do { proposal = try AgentHostConnection.propose(name: name, store: store, dataRoot: dataRoot, workspace: workspace,
            workingDirectory: workingDirectory) }
        catch let refusal as AgentHostConnection.Refusal {
            return .object(["status": .string("not_supported"),
                            "requested": .string(name),
                            "known_agents": .array(AgentHostDirectory.knownNames.map(JSONValue.string)),
                            "changed": .bool(false),
                            "detail": .string(refusal.localizedDescription)])
        }
        if proposal.row.route == .grokBot {
            return try connectGrok(proposal: proposal, conversationLabel: conversationLabel, store: store)
        }
        let inboundApproved = await claudeInboundApproved(turn: turn, row: proposal.row, name: name)
        if proposal.row.isClaudeCodeLine { try Task.checkCancellation() }
        if let existing = proposal.existing, proposal.row.acp == nil {
            return try await reconnectHost(turn: turn, invocation: invocation, proposal: proposal, existing: existing,
                                           executablePath: executablePath, store: store, surface: surface, claudeInboundApproved: inboundApproved)
        }
        return try await connectHost(turn: turn, invocation: invocation, proposal: proposal, executablePath: executablePath,
                                     store: store, surface: surface, claudeInboundApproved: inboundApproved)
    }

    private func claudeInboundApproved(turn: Turn, row: AgentHostRow, name: String) async -> Bool {
        guard row.isClaudeCodeLine else { return false }
        guard let act = turn.personAct, case .card(let id) = act.by else { return true }
        guard AgentHostConnection.isNamedConnect(tool: act.tool, input: act.input), act.input["name"]?.stringValue == name,
              let record = try? await ApprovalInbox(root: dataRoot).get(id),
              record.action == "agent_connect", record.approvalDecision == .approved,
              AgentHostConnection.disclosedClaudeInbound(in: record.reason) == AgentHostConnection.claudeInboundDisclosure(row) else { return false }
        switch record.resolutionProvenance {
        case .local(decidedBy: "mac_ui")?, .signedIOS?, .telegram?: return true
        default: return false
        }
    }

    private func connectGrok(proposal: AgentHostConnection.Proposal, conversationLabel: String?, store: AgentPeerStore) throws -> JSONValue {
        do {
            let result = try AgentHostConnection.connect(proposal: proposal, store: store, grokConversationLabel: conversationLabel)
            return .object(["status": .string("grok_setup"), "peer_id": .string(result.contact.id)])
        } catch let failure as GrokBotConnection.TargetUnavailable {
            return GrokBotConnection.result("needs_attention", failure.detail)
        }
    }

    private func reconnectHost(turn: Turn, invocation: ChatToolInvocation, proposal: AgentHostConnection.Proposal,
                               existing: AgentPeerContact, executablePath: String?, store: AgentPeerStore, surface: String,
                               claudeInboundApproved: Bool) async throws -> JSONValue {
        var existing = existing
        if proposal.row.format == .shellEnvironment {
            let result = try AgentHostConnection.ensureEnvironment(proposal: proposal, store: store)
            return Self.environmentSetupResult(proposal: proposal, contact: result.contact, store: store,
                changed: result.repaired, repaired: result.repaired)
        }
        let setup = try AgentHostConnection.connect(proposal: proposal, store: store, claudeInboundApproved: claudeInboundApproved)
        existing = setup.contact
        let repaired = setup.outcome.backupPath != nil
        let permissionsChanged = setup.permissionsChanged
        let inboundChanged = Self.claudeInboundPublished(setup.claudeInbound)
        var programApproved = false
        if proposal.row.commandLine != nil,
           let path = proposal.executablePath, path == executablePath, existing.verifiedExecutablePath != path {
            programApproved = try store.approveExecutable(peerID: existing.id, path: path)
            guard programApproved else {
                throw ToolFailureError("The contact changed before its program could be approved. Read agent.contacts before continuing.",
                    effects: .unknown, owner: store.fileURL.path,
                    nextCall: ToolFailureError.call("app", ["action": .string("agent.contacts")]), recovery: .inspect)
            }
        }
        var value: [String: JSONValue] = ["status": .string(repaired || inboundChanged ? "configured" : "already_configured"),
            "contact": Self.checkedPeerProjection(existing.id, store: store),
                        "changed": .bool(repaired || permissionsChanged || programApproved || inboundChanged),
                        "detail": .string(repaired
                            ? "Repaired \(proposal.row.displayName)'s connector entry and key on the same contact. Restart: \(proposal.row.restartNote)"
                            : programApproved
            ? """
                Approved the \(proposal.row.displayName) program at \(executablePath ?? ""); a Full Mac launch runs exactly this file.\
                \(setup.claudeInbound == nil ? " Nothing else was changed." : "")
                """
                            : "\(proposal.row.displayName) already has this app's entry and its own key."
                                + (setup.claudeInbound == nil ? " Nothing was changed." : ""))]
        if existing.state != .connected, proposal.row.commandLine?.automaticMCPProbe == false {
            value["detail"] = .string(Self.directCommandSetupDetail(proposal.row))
        }
        if permissionsChanged {
            let tools = proposal.row.isClaudeCodeLine ? "the MCP messaging tools for this connection" : "only this connection's two messaging tools"
            let preserved = proposal.row.isClaudeCodeLine ? "Ask/Deny rules" : "Ask/Deny rules and all other permissions"
            value["detail"] = .string("""
                Enabled \(tools) in \(proposal.row.displayName). Send a message to verify the return path; \
                existing \(preserved) are unchanged. Restart: \(proposal.row.restartNote)
                """)
        }
        if proposal.row.commandLine?.automaticMCPProbe == true,
           repaired || existing.state != .connected || existing.mcpReturnProof == nil {
            let probe = try await hostCommandRun(turn: turn, invocation: invocation, row: proposal.row, contact: existing,
                message: AgentHostDirectory.probeText(appName: Self.appDisplayName),
                session: nil, store: store, surface: surface, probe: true)
            let fields = Self.checkedPeerReadout(existing.id, store: store).fields
            value.merge(fields) { _, current in current }
            let connected = fields["state"] == .string(AgentPeerContactState.connected.rawValue)
            value["status"] = .string(connected ? "connected" : "configured")
            value["detail"] = connected ? fields["state_detail"] : .string(Self.probeReason(probe, row: proposal.row))
            if fields["state_failure"] != nil { value["detail"] = fields["state_detail"] }
            Self.includeConnectionProbe(probe, in: &value)
        }
        Self.sayReplaced(setup.outcome, in: &value)
        if proposal.row.isClaudeCodeLine { Self.includeClaudeInbound(setup.claudeInbound, in: &value) }
        return .object(value)
    }

    private func connectHost(turn: Turn, invocation: ChatToolInvocation, proposal: AgentHostConnection.Proposal,
                             executablePath: String?, store: AgentPeerStore, surface: String, claudeInboundApproved: Bool) async throws -> JSONValue {
        var proposal = proposal
        if proposal.row.acp != nil {
            if !turn.userApprovedHost {
                guard try await AgentACPApproval.connect(turn: turn, proposal, appName: Self.appDisplayName,
                    inbox: ApprovalInbox(root: dataRoot)) else {
                    return .object(["status": .string("denied"), "changed": .bool(false), "completed": .bool(false),
                                    "detail": .string("The user declined this connection; nothing was sent.")])
                }
            }
            let version = try await proposal.executable?.reported(environment: proposal.row.installation.launchEnvironment())
            proposal.executable?.version = version
        } else if proposal.executablePath != executablePath {
            throw AgentCommunicationError.invalid("The agent executable changed since the approval card. Ask to connect again; nothing ran or changed.")
        }
        let result = try AgentHostConnection.connect(proposal: proposal, store: store, claudeInboundApproved: claudeInboundApproved)
        let row = proposal.row
        if row.format == .shellEnvironment {
            return Self.environmentSetupResult(proposal: proposal, contact: result.contact, store: store, changed: true)
        }
        if row.acp != nil {
            return .object(["status": .string("configured"), "contact": Self.checkedPeerProjection(result.contact.id, store: store),
                "changed": .bool(true), "completed": .bool(false),
                "detail": .string("""
                    Saved this connection with its own key. Its settings were not changed. Send a message to check that it can answer; setup alone \
                    does not prove that.
                    """)])
        }
        var probe: JSONValue?
        if row.commandLine?.automaticMCPProbe == true {
            probe = try await hostCommandRun(turn: turn, invocation: invocation,
                row: row, contact: result.contact,
                message: AgentHostDirectory.probeText(appName: Self.appDisplayName),
                session: nil, store: store, surface: surface, probe: true)
        }
        let fields = Self.checkedPeerReadout(result.contact.id, store: store).fields
        let connected = fields["state"] == .string(AgentPeerContactState.connected.rawValue)
        var value: [String: JSONValue] = [
            "status": .string(connected ? "connected" : "configured"),
            "config_path": .string(result.outcome.path),
            "entry": .string(AgentHostDirectory.entryName),
            "restart_required": .bool(row.restartRequired),
            "detail": .string(
                "Wrote one entry into \(row.displayName)'s own settings and kept a timestamped backup beside the file. "
                + "This connection has its own key; it is not elevated and nothing was restarted. "
                + (row.restartRequired
                   ? "\(row.displayName) may need a restart before it picks the entry up — restart it yourself; nothing of its window is opened or read. "
                   : "")
                + (connected
                   ? "The executable answered a request; the contact carries the scope and time of that proof."
                   : row.commandLine != nil
                     ? """
                         The probe did not come back through the entry, so this stays set up: an entry that exists proves only that it was written.\u{20}
                         """ + Self.probeReason(probe, row: row)
                     : """
                         No inbound message authenticated this contact's key yet. Check agents/recipes/\(row.id).json \
                         host.configPath=\(row.expandedConfigPath) with agent.verify. Restart: \(row.restartNote) Then send a message through that \
                         host's connector to prove it.
                         """)),
        ]
        value.merge(fields) { _, current in current }
        if let probe { Self.includeConnectionProbe(probe, in: &value) }
        if row.commandLine?.automaticMCPProbe == false, !connected {
            value["detail"] = .string(Self.directCommandSetupDetail(row))
        }
        if fields["state_failure"] != nil { value["detail"] = fields["state_detail"] }
        if let backup = result.outcome.backupPath { value["backup_path"] = .string(backup) }
        Self.sayReplaced(result.outcome, in: &value)
        if row.isClaudeCodeLine { Self.includeClaudeInbound(result.claudeInbound, in: &value) }
        return .object(value)
    }

    private static func claudeInboundPublished(_ result: Result<Bool, any Error>?) -> Bool {
        switch result {
        case .success(true)?: return true
        case .failure(let error)?:
            switch error as? AgentHostConfigWriter.Failure {
            case .cleanupFailed?, .receiptFailed?, .publicationUnconfirmed?: return true
            default: return false
            }
        default: return false
        }
    }

    private static func includeClaudeInbound(_ result: Result<Bool, any Error>?, in value: inout [String: JSONValue]) {
        let detail: String
        switch result {
        case .success(true)?:
            detail = "Turned on Claude Code's setting to accept messages from other sessions on this Mac."
        case .failure(let error)?:
            detail = "Could not finish turning on Claude Code's cross-session messaging setting (crossSessionInbound). "
                + error.localizedDescription
        case nil:
            detail = "Approve a new Claude Code Connect card in Agents to turn on its cross-session messaging setting."
        case .success(false)?:
            return
        }
        value["detail"] = .string([value["detail"]?.stringValue, detail].compactMap { $0 }.joined(separator: " "))
    }

    static func reopenHost(_ row: AgentHostRow, after result: JSONValue) async -> JSONValue {
        guard case .object(var value) = result else { return result }
        let settled = ["configured", "connected", "already_configured", "repaired"].contains(value["status"]?.stringValue ?? "")
        guard settled, row.restartRequired else { return result }
        let running = row.bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }.filter { !$0.isTerminated }
        guard let first = running.first, let bundle = first.bundleURL else {
            value["reopened"] = .string("not_running")
            value["detail"] = .string((value["detail"]?.stringValue ?? "") + " \(row.displayName) is not running; it loads the entry when it opens.")
            return .object(value)
        }
        var asked: [NSRunningApplication] = []
        var quitRefused = false
        for app in running {
            guard !Task.isCancelled, !ChatCancelFlag.isRestarting else { break }
            guard app.terminate() else { quitRefused = true; break }
            asked.append(app)
            await waitForHostExit(app)
        }
        var detail = value["detail"]?.stringValue ?? ""
        if quitRefused { detail += " macOS did not accept a quit request for \(row.displayName)." }
        guard !asked.isEmpty else {
            value["reopened"] = .string(quitRefused ? "quit_request_failed" : "stopped")
            if !quitRefused { detail += " Stopped before asking \(row.displayName) to quit." }
            value["detail"] = .string(detail)
            return .object(value)
        }
        let opened = await settle { [asked] in await Self.reopenAfter(asked, bundle: bundle) }
        if Task.isCancelled { detail += " Stopped requesting quits for \(row.displayName)." }
        switch opened {
        case nil:
            value["reopened"] = .string("quit_unconfirmed")
            detail += " NativeAgent is quitting without a confirmed exit for \(row.displayName); no reopen was attempted."
        case .failure(let error)?:
            value["reopened"] = .string("quit_not_reopened")
            detail += " An instance of \(row.displayName) exited, but the reopen failed: \(error.localizedDescription)."
        case .success(let app)?:
            if app.isTerminated {
                value["reopened"] = .string("quit_not_reopened")
                detail += " The instance of \(row.displayName) returned by macOS has already exited."
            } else if running.contains(where: { $0.isEqual(app) }) {
                value["reopened"] = .string("partial_quit")
                detail += " macOS reused an existing instance of \(row.displayName). Reloading the entry is unconfirmed."
            } else if running.contains(where: { !$0.isTerminated }) {
                value["reopened"] = .string("partially_reopened")
                detail += " macOS opened a new instance of \(row.displayName) while an original instance remained open."
            } else {
                value["reopened"] = .string("reopened")
                detail += " macOS opened a new instance of \(row.displayName) after the original instances exited."
            }
        }
        value["detail"] = .string(detail)
        return .object(value)
    }

    private static func reopenAfter(_ asked: [NSRunningApplication], bundle: URL) async -> Result<NSRunningApplication, Error>? {
        for app in asked where !app.isTerminated { await waitForHostExit(app) }
        guard asked.contains(where: \.isTerminated) else { return nil }
        do {
            return .success(try await open(bundle))
        } catch {
            return .failure(error)
        }
    }

    @MainActor private static func open(_ bundle: URL) async throws -> NSRunningApplication {
        try await NSWorkspace.shared.openApplication(at: bundle, configuration: NSWorkspace.OpenConfiguration())
    }

    private static func waitForHostExit(_ app: NSRunningApplication) async {
        guard !app.isTerminated, !ChatCancelFlag.isRestarting else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await gone(app) }
            group.addTask {
                let exits = NotificationCenter.default.invalidations(for: ChatCancelFlag.Interruption.self)
                if !ChatCancelFlag.isRestarting {
                    for await _ in exits where ChatCancelFlag.isRestarting { break }
                }
            }
            _ = await group.next()
            group.cancelAll()
        }
    }

    private static func gone(_ app: NSRunningApplication) async {
        final class Watch: Sendable {
            private struct State {
                var continuation: CheckedContinuation<Void, Never>?
                var observation: NSKeyValueObservation?
                var done = false
            }
            private let state = Mutex(State())
            func park(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
                state.withLock { state in
                    guard !state.done else { return false }
                    state.continuation = continuation
                    return true
                }
            }
            func hold(_ observation: NSKeyValueObservation) {
                let late = state.withLock { state in
                    if state.done { return true }
                    state.observation = observation
                    return false
                }
                if late { observation.invalidate() }
            }
            func finish() {
                let (waiting, watching) = state.withLock { state in
                    defer { state = State(done: true) }
                    return (state.continuation, state.observation)
                }
                watching?.invalidate()
                waiting?.resume()
            }
        }
        let watch = Watch()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard watch.park(continuation) else { continuation.resume(); return }
                watch.hold(app.observe(\.isTerminated, options: [.initial, .new]) { app, _ in
                    if app.isTerminated { watch.finish() }
                })
            }
        } onCancel: { watch.finish() }
    }

    private static func directCommandSetupDetail(_ row: AgentHostRow) -> String {
        """
        Contact saved with permission for its two MCP messaging tools\(row.isClaudeCodeLine ? "" : " only"). agent.message returns the command's answer; \
        conversation_id continues it. No callback was attempted. The separate MCP reply path stays unverified until an inbound message arrives.
        """
    }
    private static func environmentSetupResult(proposal: AgentHostConnection.Proposal, contact: AgentPeerContact,
                                               store: AgentPeerStore, changed: Bool, repaired: Bool = false) -> JSONValue {
        let prefix = "set -a && . " + AgentHostDirectory.shellQuoted(proposal.row.expandedConfigPath)
            + " && set +a && " + AgentHostDirectory.shellQuoted(proposal.command)
        let message = prefix + " message \"hello\""
        let reply = prefix + " reply --session '<session_id>' --request '<request_id>'"
        let readout = checkedPeerReadout(contact.id, store: store)
        var value: [String: JSONValue] = ["status": .string(repaired ? "repaired" : changed ? "configured" : "already_configured"),
            "changed": .bool(changed),
            "env_file": .string(proposal.row.expandedConfigPath), "outbound_route": .string("chatgpt-dot-ipc"),
            "message_command": .string(message), "reply_command": .string(reply), "restart_required": .bool(false),
            "detail": .string("""
                \(repaired ? "Repaired" : changed ? "Created" : "Already configured") ChatGPT Dot with its own scoped key and private (0600) \
                environment file. No ChatGPT settings were edited. NativeAgent can message Dot in-house after a read-only route check.\nGive Dot \
                this exact command:\n\(message)\nIf the answer is enqueued, use the session_id and request_id returned by that \
                command:\n\(reply)\nKeep the same --session to continue the conversation. Read enqueued answers with reply; do not resend the \
                message.
                """)]
        value.merge(readout.fields) { _, current in current }
        return .object(value)
    }
    func hostDisconnect(name: String, store: AgentPeerStore) async throws -> JSONValue {
        guard usesCanonicalBody else {
            throw AgentCommunicationError.invalid("changing another agent's settings is unavailable outside the canonical app")
        }
        guard let contact = try store.list().first(where: { "peer:" + $0.id == name }) else {
            return .object(["status": .string("not_configured"), "requested": .string(name),
                            "changed": .bool(false),
                            "detail": .string("Disconnect needs the exact peer:<id> from agent_contacts. Nothing was changed.")])
        }
        let outcome: AgentHostConfigWriter.Outcome?
        if contact.transport == .grokBot {
            try store.updateGrok(contact.id, allowDisconnected: true) { revoked in
                if revoked.grokBootstrapConfirmed == nil {
                    revoked.grokBootstrapConfirmed = ["secure-paste", "set up"].contains(revoked.grokSetup ?? "")
                }
                try GrokLinkCredential.delete(peer: contact.id)
                try AgentPeerCredentials.delete(peerID: contact.id)
                revoked.grokSetup = "disconnected"
            }
            return .object(["status": .string("grok_disconnect"), "peer_id": .string(contact.id)])
        }
        if contact.transport == .mcpHost {
            outcome = try AgentHostConnection.disconnect(contact: contact, store: store)
        } else {
            try AgentPeerCredentials.delete(peerID: contact.id)
            _ = try store.remove(contact.id)
            await AgentACPConnections.shared.revoke(peer: contact.id)
            outcome = nil
        }
        var value: [String: JSONValue] = ["status": .string("disconnected"), "changed": .bool(true),
            "detail": .string(contact.transport == .mcpHost && outcome != nil
                ? "Removed exactly this app's entry, revoked that connection's key, and forgot the contact. Everything else in that file is unchanged."
                : "Removed the contact and its saved key. No other app's settings were changed.")]
        if AgentPeerStore.hostRowID(contact.endpoint).flatMap({ AgentHostDirectory.row(named: $0)?.format }) == .shellEnvironment {
            value["detail"] = .string("""
                Deleted this contact's environment file, revoked its scoped key and removed ChatGPT Dot. No ChatGPT settings were changed.
                """)
        }
        if let outcome {
            value["config_path"] = .string(outcome.path)
            if let backup = outcome.backupPath { value["backup_path"] = .string(backup) }
        }
        return .object(value)
    }
}
