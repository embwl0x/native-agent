import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `Faults+Contacts.swift` | What the contacts, their conversations and the jobs given to them say is wrong with them now |

extension Faults {
    static func contacts(_ root: URL) async throws -> [Fault] {
        let agents = NativeAgentEngine.forRoot(root).agents, conversations = AgentConversationStore(dataRoot: root)
        var faults = AgentRecipeStore.faults(dataRoot: root)
        faults += try await asked("agent.contacts", "Contacts", AgentPeerStore(dataRoot: root).fileURL) { try disconnected(root) }
        faults += try await asked("agent.conversations", "Conversations with other agents", conversations.fileURL) { try talks(conversations, root) }
        faults += try await asked("agent.jobs", "Jobs given to other agents", AgentJobStore(dataRoot: root).fileURL) { try await jobs(root) }
        faults += await agents.tasks.faults()
        return faults + agents.grok.unrestored().map { file, why in
            Fault(id: "agent.grok:" + file.lastPathComponent, title: "An answer from Grok", words: "It could not be taken from its receipt: " + why, since: nil,
                remedy: Repair.remedy(owner: file.path, nextCall: call("files.read", ["path": .string(file.path)]), tap: nil),
                page: "page:agents")
        }
    }

    private static func asked(_ id: String, _ title: String, _ file: URL, _ read: () async throws -> [Fault]) async throws -> [Fault] {
        do { return try await read() }
        catch is CancellationError { throw CancellationError() }
        catch {
            let remedy = (error as? ToolFailureError)?.remedy(defaultOwner: file.path)
                ?? Repair.remedy(owner: file.path, nextCall: call("files.read", ["path": .string(file.path)]), tap: nil)
            return [Fault(id: id, title: title, words: error.localizedDescription, since: nil, remedy: remedy, page: "page:agents", steeredBy: [])]
        }
    }

    private static func disconnected(_ root: URL) throws -> [Fault] {
        let turnedOff = try turnedOff(root)
        let since = Dictionary(turnedOff.map { ($0.peer.id, $0.since) }, uniquingKeysWith: { first, _ in first })
        return AgentPeerCredentials.credentialReads(turnedOff.map(\.peer)).compactMap { read -> Fault? in
            guard case .success(nil) = read.result, let file = AgentHostConnection.settingsPath(contact: read.peer) else { return nil }
            return Fault(id: "agent.disconnect:" + read.peer.id, title: read.peer.name,
                words: "It is disconnected here and its key is gone, but \(file) still holds this app's entry.",
                since: since[read.peer.id],
                remedy: Repair.why(owner: file, tap: "Agents → \(read.peer.name) → Disconnect agent"), page: "page:agents")
        }
    }

    static func settingsLeft(_ root: URL) -> [URL] {
        ((try? turnedOff(root)) ?? []).compactMap { AgentHostConnection.settingsPath(contact: $0.peer) }.map { URL(fileURLWithPath: $0) }
    }

    private static func turnedOff(_ root: URL) throws -> [(peer: AgentPeerContact, since: Date)] {
        let offers = try AgentDiscoveryOffer.checkedRead(root)
        return try AgentPeerStore(dataRoot: root).list().compactMap { peer in
            guard peer.transport == .mcpHost, let since = AgentPeerStore.hostRowID(peer.endpoint).flatMap({ offers[$0]?.declinedAt }) else { return nil }
            return (peer, since)
        }
    }

    private static func talks(_ store: AgentConversationStore, _ root: URL) throws -> [Fault] {
        try store.recordsUnlocked().flatMap { row -> [Fault] in
            func named(_ args: [String: JSONValue] = [:]) -> [String: JSONValue] {
                ["agent": JSONValue.string(row.agent), "conversation": .string(row.id)].merging(args) { _, own in own }
            }
            func fault(_ part: String, _ words: String, since: Date?, steeredBy: [String]?, _ nextCall: JSONValue, page: String = "page:agents",
                       instruction: String? = nil) -> Fault {
                Fault(id: "agent.conversation:" + row.id + ":" + part, title: "\(row.name), \(row.label)", words: words, since: since,
                    remedy: Repair.remedy(owner: "The conversation with " + row.name, nextCall: nextCall, tap: nil, instruction: instruction),
                    page: page, steeredBy: steeredBy)
            }
            func stoppable(_ part: String, _ words: String, since: Date?, steeredBy: [String]?, stop: [String: JSONValue] = [:],
                           read: [String: JSONValue] = [:]) -> Fault {
                let lever = (try? call("agent.cancel", named(stop)).serialize(pretty: false)) ?? "agent.cancel"
                return fault(part, words, since: since, steeredBy: steeredBy, call("agent.read", named(read)), page: "chat:" + row.scopeSessionID,
                    instruction: "Only the chat it was sent from can let it go: in chat:\(row.scopeSessionID), \(lever)")
            }
            func steering(_ send: String) -> [String]? {
                (try? ExperienceStore.at(root).recordedExperience(send))?.steeredBy.flatMap { $0.contains("unrecorded") ? nil : $0 }
            }
            var faults: [Fault] = []
            if let why = row.notice?.undelivered {
                faults.append(fault("news", "News from it could not be brought here: " + why, since: row.updatedAt, steeredBy: nil,
                    call("agent.read", named())))
            }
            if AgentConversationSession.abandoned(row) {
                faults.append(stoppable("send", "A message to it was cut off, and nothing here follows it now. Whether it arrived is not known.",
                    since: row.operationStartedAt, steeredBy: steering(row.operationID)))
            }
            if AgentConversationSession.queueUnattended(row) {
                let queued = row.queued ?? [], sources = queued.compactMap(\.steeredBy)
                faults.append(stoppable("queue", "Messages wait in line for it, and nothing here is sending them.", since: queued.map(\.queuedAt).min(),
                    steeredBy: queued.isEmpty || sources.count < queued.count ? nil : Set(sources.joined()).sorted(), stop: ["clear_queue": .bool(true)]))
            }
            let held = (row.exchanges ?? []).compactMap { exchange -> (AgentConversationExchange, HeldSend)? in
                guard exchange.status == "held" else { return nil }
                let record = store.held.read(exchange.id)
                return record.owed ? (exchange, record) : nil
            }
            guard !held.isEmpty else { return faults }
            let lines = try ContactThread.lines(dataRoot: root, owner: String(row.agent.dropFirst("peer:".count)), reaching: Set(held.map(\.0.id)))
            return faults + held.compactMap { exchange, record -> Fault? in
                do { _ = try AgentConversationStore.heldItem(exchange, in: row, record: record, lines: lines); return nil }
                catch {
                    let words = "A message held for it cannot go: " + error.localizedDescription
                    let sources = steering(exchange.id), part = "held:" + exchange.id, one = ["exchange": JSONValue.string(exchange.id)]
                    if let sent = record.sent, sent.contact == row.agent, sent.row == row.id {
                        guard sent.byPerson == true else {
                            return fault(part, words, since: exchange.sentAt, steeredBy: sources, call("agent.cancel", named(one)))
                        }
                        return stoppable(part, words, since: exchange.sentAt, steeredBy: sources, stop: one, read: one)
                    }
                    let file = record.missing ? nil : store.held.file(exchange.id)?.path
                    return fault(part, words, since: exchange.sentAt, steeredBy: sources,
                        file.map { call("files.read", ["path": .string($0)]) } ?? call("agent.read", named(one)))
                }
            }
        }
    }

    private static func jobs(_ root: URL) async throws -> [Fault] {
        let returns = await OwedReturns.shared.waiting(root)
        var faults: [Fault] = []
        for job in try AgentJobStore(dataRoot: root).jobs() {
            func fault(_ part: String, _ words: String, since: Date?, _ nextCall: JSONValue) -> Fault {
                Fault(id: "agent.job:" + job.id + ":" + part, title: "\(job.name), \(job.id)", words: words, since: since,
                    remedy: Repair.remedy(owner: "The job " + job.id, nextCall: nextCall, tap: nil), page: "job:" + job.id, steeredBy: job.steering)
            }
            if job.returnOwed == true, let why = returns[job.id] {
                faults.append(fault("return", "It has news that could not be brought to the conversation that gave it: " + why, since: job.updatedAt,
                    call("agent.read", ["agent": .string(job.agent), "job": .string(job.id)])))
            }
            if await AgentJobFlights.shared.unattended(job, dataRoot: root) {
                faults.append(fault("run", "It is marked as working, and nothing here follows it, so its ending will not come by itself.",
                    since: job.updatedAt, call("agent.cancel", ["job": .string(job.id)])))
            }
        }
        return faults
    }

    static func call(_ action: String, _ args: [String: JSONValue]) -> JSONValue {
        .object(["tool": .string("app"), "input": .object(["action": .string(action), "args": .object(args)])])
    }
}

extension AgentContactTasks {
    func faults() -> [Fault] {
        let report = Faults.call("doctor.support_report", [:]), unsettled: [String: String], unread: [Asked.Unreadable]
        do { (unsettled, unread) = (try unsettledTasks(), try asked.unread()) }
        catch {
            return [Fault(id: "agent.tasks", title: "Messages from other agents",
                words: "What they sent could not be read: " + error.localizedDescription, since: nil,
                remedy: Repair.remedy(owner: Asked.url(dataRoot).path, nextCall: report, tap: nil), page: "page:agents", steeredBy: [])]
        }
        let waiting = launchRecovered ? unsettled.filter { records[$0.key] == nil } : [:]
        let damaged = unread.map { lost -> Fault in
            Fault(id: "\(lost.door.rawValue):\(lost.key)", title: lost.door.name,
                words: "Its saved record does not read, so what became of it is not known. Every other one goes on.", since: nil,
                remedy: Repair.remedy(owner: lost.place, nextCall: report, tap: nil,
                    instruction: "The record is kept as it is. The support report is for NativeAgent's maintainer; its work must not be sent again."),
                page: "page:agents")
        }
        return damaged + waiting.map { id, owner -> Fault in
            let why = waitingPickup[id].map { ": " + $0 } ?? "."
            return Fault(id: "agent.task:" + id, title: "A message from another agent",
                words: "It came before the app restarted and is not picked up yet" + why, since: nil,
                remedy: Repair.remedy(owner: "The task " + id, nextCall: Faults.call("agent.read", ["agent": .string("peer:" + owner)]), tap: nil,
                    instruction: "It is picked up when its sender reads the task again, and each time the app starts; its sender must not resend it."),
                page: "page:agents", steeredBy: ["peer:" + owner])
        }
    }
}
