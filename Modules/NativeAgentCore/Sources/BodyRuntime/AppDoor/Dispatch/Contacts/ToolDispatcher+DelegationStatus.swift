import NativeAgentCore
import NativeAgentShared
import Foundation
import PersistenceCore
// Blueprint: | `ToolDispatcher+DelegationStatus.swift` | `ToolDispatcher` `impl_delegation_status` |


extension ToolDispatcher {

    func impl_delegation_status(invocation: ChatToolInvocation, input: DelegationStatusArgs) async throws -> JSONValue {
        let projector = DelegationStatusProjector(configRoot: agentBridgeConfigRoot, dataRoot: dataRoot)
        let limit = max(1, min(input.limit ?? 8, 12))
        let offset = max(0, input.offset ?? 0)
        let agentFilter = try Self.delegationStatusAgentFilter(conversation: invocation.conversation, input.agent, dataRoot: dataRoot)
        let fullDetail = input.detail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "full"
        let snapshot = projector.readSnapshot(limit: limit, offset: offset, agent: agentFilter)
        let matchedCount = snapshot.matchedCount
        let peers = try AgentPeerStore(dataRoot: dataRoot).list()
        let sources = snapshot.sources.filter { $0.status != "absent" }
        let evidenceStatus: String
        if sources.isEmpty {
            evidenceStatus = "no_evidence"
        } else if sources.contains(where: { $0.status == "partial" || $0.status == "unavailable" }) {
            evidenceStatus = sources.contains(where: { $0.status == "available" || $0.status == "partial" })
                ? "partial" : "unavailable"
        } else {
            evidenceStatus = "ok"
        }
        let deliveries = snapshot.jobs
        let moreDeliveries = matchedCount - offset > limit
        var response: [String: JSONValue] = [
            "status": .string(evidenceStatus),
            "source_availability": .array(sources.map(\.json)),
            "projection_schema_version": .int(4),
            "count": .int(Int64(deliveries.count)),
            "matched_count": .int(Int64(matchedCount)),
            "returned_count": .int(Int64(deliveries.count)),
            "offset": .int(Int64(offset)),
            "deliveries_has_more": .bool(moreDeliveries),
            "detail": .string(fullDetail ? "full" : "compact"),
            "open_count": .int(Int64(snapshot.openDeliveryCount)),
            "delivery_lost_count": .int(Int64(deliveries.count { $0.deliveryOutcome == "lost" })),
            "delivery_unknown_count": .int(Int64(snapshot.unknownDeliveryCount)),
            "deliveries": .array(deliveries.map { job in
                let value = PeerDataTaintDispatcher.labelled(fullDetail ? job.toJSON() : job.toCompactJSON(), agent: job.agent, dataRoot: dataRoot)
                guard case .object(var object) = value,
                      let who = peers.first(where: { "peer:" + $0.id == job.agent }) else { return value }
                object["agent_name"] = .string(who.name)
                return .object(object)
            }),
            "note": .string("""
                agent.read {job} opens one job. next_offset advances both lists. For jobs alone stop when jobs_has_more is false. \
                count and matched_count describe reply deliveries. Check source_availability for gaps. \
                An empty or partial projection cannot rule out work. Unknown delivery does not establish loss.
                """),
        ]
        do {
            let given = try AgentJobStore(dataRoot: dataRoot).jobs()
                .filter { agentFilter == nil || $0.agent == agentFilter }
                .sorted { ($0.startedAt, $0.id) > ($1.startedAt, $1.id) }
            response["jobs_open"] = .int(Int64(given.count { !$0.state.isTerminal }))
            response["jobs_total"] = .int(Int64(given.count))
            response["jobs_has_more"] = .bool(given.count - offset > limit)
            response["jobs"] = .array(given.dropFirst(offset).prefix(limit).map { job in
                var row: [String: JSONValue] = ["job": .string(job.id), "agent": .string(job.agent), "name": .string(job.name),
                    "state": .string(job.progressState), "kind": .string(job.kind), "brief": .string(String(job.currentBrief.prefix(160))),
                    "started_at": .string(NativeTimestampFormat.fractionalZulu(job.startedAt)),
                    "read_with": .object(["action": .string("agent.read"), "args": .object(["agent": .string(job.agent), "job": .string(job.id)])])]
                if job.isOwn { row["conversation"] = .string(job.id) }
                if let helper = job.helper { row["as"] = .string(helper.name) }
                if let verdict = job.check?.verdict { row["check"] = .string(verdict.rawValue) }
                if job.state.isTerminal {
                    row["ending"] = .string(job.returnOnce)
                    row["judgment"] = .string(job.judgment ?? "not yet judged")
                }
                if let ended = job.endedAt { row["ended_at"] = .string(NativeTimestampFormat.fractionalZulu(ended)) }
                return .object(row)
            })
        } catch {
            response["jobs_unavailable"] = .string("Your jobs could not be read: \(error.localizedDescription)")
        }
        let more = moreDeliveries || response["jobs_has_more"] == .bool(true)
        response["has_more"] = .bool(more)
        if more { response["next_offset"] = .int(Int64(offset + limit)) }
        return .object(response)
    }

    static func delegationStatusAgentFilter(conversation: AgentConversationContext, _ agent: String?, dataRoot: URL) throws -> String? {
        guard let s = agent else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "all" { return nil }
        let named = try AgentConversationRouting.namingSavedContact(conversation: conversation, "agent_read", ["agent": .string(trimmed)],
            dataRoot: dataRoot)
        if case .string(let target)? = named["agent"] { return target }
        return trimmed
    }
}
