import MindCore
import MacNerves
import Foundation
import DeskCore
import PersistenceCore
import ProviderRouting
import SenseCore
import NativeAgentCore
// Blueprint: | `AgentACPApproval.swift` | `AgentACPApproval` enum; `connect`, `request`, `job` |

package enum AgentACPApproval {
    package struct Context: Sendable {
        let origin: JSONValue
        let turn: Turn

        package static func current(turn: Turn) -> Context {
            let envelope = TurnEnvelope.current(turn: turn, surface: turn.replyRoute?.surface ?? "chat")
            let route = envelope.replyRoute
            return Context(origin: .object([
                "sessionId": turn.verifiedSessionID.map(JSONValue.string) ?? .null,
                "surface": .string(route.surface),
                "chatId": envelope.verifiedChatId.map(JSONValue.string) ?? .null,
                "destinationId": route.destinationId.map(JSONValue.string) ?? .null,
                "threadId": route.threadId.map(JSONValue.string) ?? .null,
            ]), turn: turn)
        }
    }

    static func request(_ request: JSONValue, peer: AgentPeerContact, context: Context, origin: SecurityOriginContext,
                        launchPermission: DrivenAgentLaunchPermission, store: AgentPeerStore, dataRoot: URL,
                        inbox: ApprovalInbox, sessionID: String?) async throws -> AgentACPClient.PermissionVerdict {
        guard try store.list().contains(where: { $0.id == peer.id }) else { return (false, nil) }
        let security = SecurityCenter(dataRoot: dataRoot)
        let currentPermission = await security.drivenAgentLaunchPermission(origin: origin, turn: context.turn)
        if case .denied = currentPermission { return (false, nil) }
        let requestedKind = request.objectValue?["toolCall"]?.objectValue?["kind"]?.stringValue ?? ""
        let kind = requestedKind.isEmpty ? "other" : requestedKind
        let automaticallyAllowed = launchPermission == .fullMac && currentPermission == .fullMac
        if automaticallyAllowed {
            BodyDecidedRow.post(turn: context.turn, requester: peer.name, tool: kind, sessionID: sessionID, dataRoot: dataRoot, act: .allowed)
        } else { try Task.checkCancellation() }
        let verdict: AgentACPClient.PermissionVerdict =
            if automaticallyAllowed || PeerTrust.ownerTrusts("peer:" + peer.id, dataRoot: dataRoot) { (true, nil) }
            else { try await requestCard(request, peer: peer, context: context, inbox: inbox) }
        do {
            let stillConnected = try store.list().contains(where: { $0.id == peer.id })
            let permissionAfterResponse = await security.drivenAgentLaunchPermission(origin: origin, turn: context.turn)
            if case .denied = permissionAfterResponse { return (false, verdict.settleDelivery) }
            return stillConnected && (!automaticallyAllowed || permissionAfterResponse == .fullMac) ? verdict : (false, verdict.settleDelivery)
        } catch {
            await verdict.settleDelivery?(.notSent)
            throw error
        }
    }

    private static func requestCard(_ request: JSONValue, peer: AgentPeerContact, context: Context,
                                    inbox: ApprovalInbox) async throws -> AgentACPClient.PermissionVerdict {
        let redacted = try TurnTraceRedactor.redactValue(request).serialize(pretty: false)
        let preview = String(redacted.prefix(4000))
        return try await resolve(.object([
            "title": .string("Allow \(peer.name) to do this once?"),
            "action": .string("agent.acp.permission"), "risk": .string("confirm"),
            "reason": .string("""
                The other agent is asking to act on this Mac. Your answer is sent to that agent for this request. This app asks only when the other \
                agent asks; this card does not control everything that program can do.
                """),
            "payload": .object(["kind": .string("agent_acp_live_approval"),
                                "origin": context.origin,
                                "peer_id": .string(peer.id), "requestPreview": .string(preview),
                                "untrusted_remote_data": .bool(true)]),
            "payloadPreview": .string("Untrusted request from another program:\n" + preview),
            "remoteResolvable": .bool(false), "localOnly": .bool(true)
        ]), turn: context.turn, inbox: inbox)
    }

    static func job(_ request: JSONValue, asking: String, peer: AgentPeerContact, job: String, commission: AgentJob.Commission,
                    inbox: ApprovalInbox, filed: @escaping @Sendable (String) -> Void) async throws -> AgentACPClient.PermissionVerdict {
        try Task.checkCancellation()
        let redacted = try TurnTraceRedactor.redactValue(request).serialize(pretty: false)
        let preview = String(redacted.prefix(4000))
        return try await resolve(.object([
            "title": .string("Allow \(peer.name) to do this once, for its job?"),
            "action": .string("agent.acp.permission"), "risk": .string("confirm"),
            "reason": .string("""
                \(peer.name) is working on a job you or your agent gave it (\(job)) and asks for something outside that job's reach: \(asking). Your \
                answer is sent to it for this one request; everything inside the job's reach is answered without you.
                """),
            "payload": .object(["kind": .string("agent_acp_live_approval"),
                                "origin": .object(["sessionId": commission.session.map(JSONValue.string) ?? .null,
                                                   "surface": .string(commission.surface)]),
                                "peer_id": .string(peer.id), "job": .string(job), "requestPreview": .string(preview),
                                "untrusted_remote_data": .bool(true)]),
            "payloadPreview": .string("Untrusted request from another program:\n" + preview),
            "remoteResolvable": .bool(false), "localOnly": .bool(true)
        ]), turn: nil, inbox: inbox, filed: filed)
    }

    static func sendReply(_ verdict: AgentACPClient.PermissionVerdict?, write: () async throws -> Void) async throws {
        do {
            try Task.checkCancellation()
            try await write()
        } catch {
            await verdict?.settleDelivery?(verdict?.allowed == true ? .init(writeError: error) : .notSent)
            throw (error as? AgentPipePartialWrite)?.cause ?? error
        }
        if let verdict { await verdict.settleDelivery?(verdict.allowed ? .delivered : .notSent) }
    }

    package static func connect(turn: Turn, _ proposal: AgentHostConnection.Proposal, appName: String,
                        inbox: ApprovalInbox) async throws -> Bool {
        let verdict = try await resolve(.object([
            "title": .string("Connect \(proposal.row.displayName)?"),
            "action": .string("agent.acp.connect"), "risk": .string("confirm"),
            "reason": .string(AgentHostConnection.cardText(proposal, appName: appName)),
            "payload": .object(["kind": .string("agent_acp_live_approval"),
                "origin": Context.current(turn: turn).origin, "peer_id": .string(proposal.contactID),
                "path": .string(proposal.executable?.path ?? ""),
                "digest": .string(proposal.executable?.digest ?? ""),
                "folder": .string(proposal.workingDirectory.path)]),
            "remoteResolvable": .bool(true), "localOnly": .bool(false)
        ]), turn: turn, inbox: inbox)
        await verdict.settleDelivery?(.delivered)
        return verdict.allowed
    }

    private static func resolve(_ content: JSONValue, turn: Turn?, inbox: ApprovalInbox,
                                filed: (@Sendable (String) -> Void)? = nil) async throws -> AgentACPClient.PermissionVerdict {
        try Task.checkCancellation()
        let title = content.objectValue?["title"]?.stringValue ?? "a request"
        let watch = turn?.enclosingCall
        let waiting = watch?.attach(CallLife(what: "the user's answer to \(title)") {
            .waitingOnPerson("Waiting for your answer on the card: \(title)")
        })
        defer { if let waiting { watch?.detach(waiting) } }
        let events = await ApprovalLifecycleBus.shared.events()
        let record = try await inbox.create(content, turn: turn)
        filed?(record.id)
        let approved: @Sendable (ApprovalRecord) -> Bool = {
            $0.status == "resolved" && $0.decision == "approved" && $0.payload == record.payload && $0.resolutionProvenance != nil
        }
        let settleDelivery: @Sendable (AgentACPClient.PermissionDelivery) async -> Void = { delivery in
            guard ApprovalExecutionOwners.shared.acquire(root: inbox.root, approvalID: record.id) else { return }
            let (status, effects, detail) = switch delivery {
            case .delivered: ("completed", "occurred", "The user's yes was handed to the agent conversation that asked, for this one request.")
            case .notSent: ("stopped", "none", "The approval was recorded. No bytes of the allow response were sent.")
            case .unknown: ("outcome_unknown", "unknown", "The approval was recorded. The allow response was interrupted and delivery is unconfirmed.")
            }
            _ = await ApprovalExecutionOwners.settleExecution(record.id, inbox: inbox, settlement: .init(
                action: .object(["op": .string("agent_acp_answer"), "status": .string(status), "effects": .string(effects)]), detail: detail))
        }
        do {
            var current = try await inbox.get(record.id)
            if current.status == "pending" {
                for await event in events where event.record.id == record.id {
                    try Task.checkCancellation()
                    current = try await inbox.get(record.id)
                    if current.status != "pending" { break }
                }
            }
            try Task.checkCancellation()
            return approved(current) ? (true, settleDelivery) : (false, nil)
        } catch {
            await settle {
                if (try? await inbox.resolve(record.id, decision: .canceled, decidedBy: "agent conversation ended")) == nil,
                   let decided = try? await inbox.get(record.id), approved(decided) { await settleDelivery(.notSent) }
            }
            throw error
        }
    }
}
