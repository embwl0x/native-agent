import Foundation
import GRDB
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `WorkGiven.swift` | The same page of commissioned jobs and separate reply receipts for agent.jobs and the agent's room. |

struct WorkGiven: DoorAnswer {
    struct Source: Codable, Sendable {
        let source: String
        let agent: String
        var status = "available"
        var readableRecords = 0
        var malformedRecords = 0
        var unreadableFiles = 0
        var detail: String?

        mutating func gap(_ message: String) {
            status = "partial"
            detail = [detail, message].compactMap { $0 }.joined(separator: "\n")
        }
    }

    struct Pair: DoorAnswer {
        let job: JobEntry?
        let delivery: DeliveryEntry?
    }

    var jobs: [JobEntry]? = nil
    var jobsOpen: Int? = nil
    var jobsTotal: Int? = nil
    var jobsHasMore: Bool? = nil
    var jobsUnavailable: String? = nil
    let deliveries: [DeliveryEntry]
    let deliveriesTotal: Int
    let deliveriesHasMore: Bool
    let openCount: Int
    let deliveryUnknownCount: Int
    let sourceAvailability: [Source]
    var hasMore = false
    var nextOffset: Int? = nil
    var detail: String? = nil

    var status: String {
        if jobsUnavailable != nil { return "partial" }
        if sourceAvailability.allSatisfy({ $0.status == "unavailable" }) { return "unavailable" }
        return sourceAvailability.contains { $0.status != "available" } ? "partial" : "ok"
    }

    static func read(store: AgentJobStore, dataRoot: URL, turn: Turn?, agent: String? = nil, audience: AgentScreen.WorkAudience? = nil,
                     limit: Int, offset: Int = 0, reach: Reach = .mind, settled: Bool = false, whole: Bool = false) throws -> WorkGiven {
        let (rows, availability) = receipts(root: dataRoot, agent: agent, audience: audience)
        var sources = availability
        let open = rows.count(where: \.owed), unknown = rows.count { $0.standing == .unconfirmed }
        let listed = settled ? rows : rows.filter { $0.owed || $0.standing == .unconfirmed }
        let page = Array(listed.dropFirst(offset).prefix(limit))
        var names: [String: String] = [:]
        do {
            for contact in try AgentPeerStore(dataRoot: dataRoot).list() { names["peer:" + contact.id] = contact.name }
        } catch {
            sources.append(Source(source: "contacts", agent: "self", status: "unavailable", unreadableFiles: 1, detail: error.localizedDescription))
        }
        func delivery(_ row: ReplyReceipt) -> DeliveryEntry {
            var entry = DeliveryEntry(row, whole: whole)
            entry.agentName = names[row.agent]
            return entry
        }
        func shown(_ job: AgentJob) -> JobEntry {
            var entry = JobEntry(named: job, state: job.progressState)
            entry.kind = job.kind
            entry.brief = String(job.currentBrief.prefix(160))
            entry.startedAt = NativeTimestampFormat.fractionalZulu(job.startedAt)
            entry.endedAt = job.endedAt.map(NativeTimestampFormat.fractionalZulu)
            entry.readWith = job.readWith
            AgentJobs.whose(job, into: &entry, dataRoot: dataRoot)
            if job.isOwn { entry.sessionID = job.id }
            entry.as = job.helper.map { .init(helper: $0.id.uuidString.lowercased(), name: $0.name) }
            entry.check = job.check.map { .init(verdict: $0.verdict.rawValue) }
            if job.state.isTerminal {
                entry.ending = job.returnOnce
                entry.judgment = job.judgment ?? "not yet judged"
            }
            return entry
        }
        let kept = Result {
            try store.jobs().filter { (agent == nil || $0.agent == agent) && audience?.allows($0.commission.session) != false }
                .sorted { ($0.startedAt, $0.id) > ($1.startedAt, $1.id) }
        }
        let given = (try? kept.get()) ?? [], standing = settled ? given : given.filter { !$0.state.isTerminal || $0.judgment == nil }
        let mine = Array(standing.dropFirst(offset).prefix(limit))
        var spent = 0
        let pairs = try reach.told(0..<max(page.count, mine.count), spent: &spent) { at in
            Pair(job: mine.indices.contains(at) ? shown(mine[at]) : nil, delivery: page.indices.contains(at) ? delivery(page[at]) : nil)
        }
        for job in mine.prefix(pairs.count) { job.observed(by: turn) }
        let deliveries = pairs.compactMap(\.delivery), jobs = pairs.compactMap(\.job)
        var answer = WorkGiven(deliveries: deliveries, deliveriesTotal: rows.count, deliveriesHasMore: listed.count - offset > deliveries.count,
            openCount: open, deliveryUnknownCount: unknown, sourceAvailability: sources)
        switch kept {
        case .success:
            answer.jobsOpen = given.count { !$0.state.isTerminal }
            answer.jobsTotal = given.count
            answer.jobs = jobs
            answer.jobsHasMore = standing.count - offset > jobs.count
        case .failure(let error): answer.jobsUnavailable = "Your jobs could not be read: \(error.localizedDescription)"
        }
        answer.hasMore = answer.deliveriesHasMore || answer.jobsHasMore == true
        if answer.hasMore { answer.nextOffset = offset + pairs.count }
        if answer.status != "ok" { answer.detail = "Some sources were unreadable. Counts cover readable records only." }
        return answer
    }

    static func receipts(root: URL, agent: String? = nil, audience: AgentScreen.WorkAudience? = nil, id: String? = nil)
        -> ([ReplyReceipt], [Source]) {
        let life: String
        do { life = try DataRootLife.current(in: root) }
        catch { return ([], [Source(source: "life-id", agent: "self", status: "unavailable", detail: error.localizedDescription)]) }
        var rows: [ReplyReceipt] = [], sources: [Source] = [], seen = Set<String>()
        let asked = Asked.at(root)
        for door in ReplyCompletionLedger.delegationDoors {
            var source = Source(source: door.rawValue, agent: "self")
            do {
                let key = id.map(ReplyCompletionLedger.State.key)
                for lost in try asked.unread([door]) where key == nil || key == lost.key {
                    source.malformedRecords += 1
                    source.gap(lost.localizedDescription)
                }
                for saved in try asked.rows([door], where: key == nil ? "1" : "key = ?", key == nil ? [] : [key], answers: false) {
                    do {
                        let reply = try ReplyReceipt(saved, life: life, root: root)
                        source.readableRecords += 1
                        guard let reply, (id == nil || id == reply.id), (agent == nil || reply.agent == agent),
                              audience?.allows(reply.session) != false, seen.insert(reply.identity).inserted else { continue }
                        rows.append(reply)
                    } catch {
                        if error is DecodingError || error is ReplyCompletionLedger.LifecycleError { source.malformedRecords += 1 }
                        else { source.unreadableFiles += 1 }
                        source.gap("Reply \(saved.row.key) could not be read: \(error.localizedDescription)")
                    }
                }
            } catch {
                source.status = "unavailable"
                source.detail = error.localizedDescription
            }
            sources.append(source)
        }
        rows.sort { ($0.at ?? .distantPast, $0.id, $0.source) > ($1.at ?? .distantPast, $1.id, $1.source) }
        return (rows, sources)
    }
}
