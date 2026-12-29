import Synchronization
import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `Attention.swift` | Intake, posting and settlement of happenings, batches and thoughts |

public enum Attention {
    public static let stream = Happening.stream
    public static let streamTitle = "Thoughts"
    public static let detailSource = "attention"
    public static let weighKind = "attention.weigh", igniteKind = "attention.ignite", restoreKind = "attention.restore",
        wakeKind = "attention.wake", nightKind = "attention.night", heardKind = "attention.heard"
    package static let promiseKind = "attention.promises"
    public static let batchKind = "attention.batch", batchEndKind = "attention.batch.terminal"
    package static let superseded = "attention.superseded"
    static let batchClaimKind = "attention.batch.claim"
    static let batchVerdictKind = "attention.batch.verdict"
    public static let horizon = ExperienceStore.detailHorizon
    public static let thoughtRecordLimit = 4_096
    private static let intake = Mutex<(any AttentionIntake)?>(nil)
    private static let pendingPosts = WorkDrain()
    private static let log = ModuleLog(category: "Attention")

    public static func install(_ taker: (any AttentionIntake)?) { intake.withLock { $0 = taker } }
    static var installed: (any AttentionIntake)? { intake.withLock { $0 } }

    @discardableResult
    public static func post(_ happening: Happening, dataRoot: URL) -> Task<Void, Never> {
        pendingPosts.launch {
            _ = try? await commit(happening, dataRoot: dataRoot, checked: false)
        }
    }

    public static func joinPendingPosts() async {
        await pendingPosts.drain()
    }

    public static func postChecked(_ happening: Happening, dataRoot: URL) async throws {
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            pendingPosts.launch {
                do {
                    try await commit(happening, dataRoot: dataRoot, checked: true)
                    completion.resume()
                } catch {
                    completion.resume(throwing: error)
                }
            }
        }
    }

    package static func postMoment(_ happening: Happening, dataRoot: URL, hour: Experience? = nil) async throws {
        try await commit(happening, dataRoot: dataRoot, checked: false, moment: true, hour: hour)
    }

    package static func postCausalMoment(_ happening: Happening, prefix: String, result: String, baseline: String?,
                                         source: String?, dataRoot: URL) -> Task<Void, Never> {
        pendingPosts.launch {
            _ = try? await commit(happening, dataRoot: dataRoot, checked: false, causal: (prefix, result, baseline, source))
        }
    }

    @concurrent private static func commit(_ happening: Happening, dataRoot: URL, checked: Bool, moment: Bool = false, hour: Experience? = nil,
                                           causal: (prefix: String, result: String, baseline: String?, source: String?)? = nil) async throws {
        let store = ExperienceStore.at(dataRoot)
        let born = Experience(id: happening.id, kind: .happening, cause: [happening.cause, causal?.source].compactMap { $0 },
            evidence: causal.map { [.init(source: "causal-result", id: $0.result)] } ?? [], addressedTo: [happening.destination],
            owes: happening.owed ? [happening.destination: .init(to: happening.destination)] : [:], happening: happening,
            steeredBy: Array(Set((happening.peers ?? []) + (happening.elevated ?? []))).sorted())
        if let hour {
            if let saved = try await store.beginHour(hour, moment: born) { await installed?.took(saved) }
            return
        }
        do {
            let inserted: Experience?
            if let causal {
                inserted = try await store.beginCausalMoment(born, oncePrefix: causal.prefix, result: causal.result,
                                                             baseline: causal.baseline)
            } else {
                inserted = try await store.insertExperience(born, durable: checked || moment)
            }
            let saved: Experience
            if let inserted { saved = inserted }
            else if checked {
                guard let existing = try await store.experience(happening.id) else { throw RecordError.missingHappening(happening.id) }
                saved = existing
            } else { return }
            guard let committed = saved.happening else { throw RecordError.missingHappening(happening.id) }
            if checked {
                guard committed.shows?.count != Happening.showsLimit || committed.showsDigest != nil else {
                    throw RecordError.missingReturnDigest(happening.id)
                }
                guard committed.shows == happening.shows, committed.showsDigest == happening.showsDigest else {
                    throw ExperienceStore.LawError.reused(happening.id)
                }
            }
            if inserted != nil || saved.owes[committed.destination]?.phase.isSettled == false { await installed?.took(saved) }
        } catch {
            log("happening %@ handoff did not complete: %@", happening.id, error.localizedDescription)
            throw error
        }
    }

    package static func enrich(_ record: String, summaries: [(Int, String)], dataRoot: URL) async throws {
        let store = ExperienceStore.at(dataRoot)
        try await store.append(summaries.map { .mailSummary(index: $0.0, text: $0.1) }, to: record, durable: true)
        guard let saved = try await store.experience(record) else { throw RecordError.missingHappening(record) }
        await installed?.enriched(saved)
    }

    public static func arrived() {
        guard let taker = installed else { return }
        Task.detached { await taker.arrived() }
    }


    public static func owed(dataRoot: URL) async throws -> [Experience] {
        try await ExperienceStore.at(dataRoot).open(kind: .happening).filter { $0.happening?.owed == true }
    }

    public static func accept(_ happenings: [Experience], by evidence: Experience.Ref, dataRoot: URL) async throws {
        try await ExperienceStore.at(dataRoot).finishAttention(happenings.map(\.id), by: evidence)
    }

    public struct Batch: Codable, Sendable, Equatable {
        public let route: String
        public let deliveryID: String
        public let members: [String]
        public let digest: String
        package let context: Data?

        public init(route: String, deliveryID: String, members: [String], digest: String) {
            self.init(route: route, deliveryID: deliveryID, members: members, digest: digest, context: nil)
        }

        package init(route: String, deliveryID: String, members: [String], digest: String, context: Data?) {
            self.route = route; self.deliveryID = deliveryID; self.members = members; self.digest = digest; self.context = context
        }
    }

    public struct BatchEnd: Codable, Sendable, Equatable {
        public enum Status: String, Codable, Sendable { case completed, stopped }
        public let deliveryID: String
        public let status: Status
        public let evidence: Experience.Ref

        public init(deliveryID: String, status: Status, evidence: Experience.Ref) {
            self.deliveryID = deliveryID; self.status = status; self.evidence = evidence
        }
    }

    @concurrent public static func accept(_ batch: Batch, dataRoot: URL) async throws -> Batch {
        try await ExperienceStore.at(dataRoot).acceptAttentionBatch(batch)
    }

    public static func batches(on route: String, dataRoot: URL) async throws -> [(batch: Batch, end: BatchEnd?)] {
        try await ExperienceStore.at(dataRoot).attentionBatches(on: route).map { ($0.batch, $0.end) }
    }

    package struct BatchState: Sendable {
        package let batch: Batch
        package let reader: String?
        package let end: BatchEnd?
        package let verdict: BatchEnd?
    }

    package static func batch(_ id: String, on route: String, dataRoot: URL) async throws -> BatchState? {
        try await ExperienceStore.at(dataRoot).attentionBatch(id, on: route)
    }

    package static func openBatches(on route: String, dataRoot: URL) async throws -> [BatchState] {
        try await ExperienceStore.at(dataRoot).attentionBatches(on: route, openOnly: true)
    }

    package static func requiresSettlement(_ checkpoint: TurnCheckpoint, dataRoot: URL) throws -> Bool {
        try ExperienceStore.at(dataRoot).attentionOwed(by: checkpoint)
    }

    package static func claim(_ batch: Batch, reader: String, dataRoot: URL) async throws -> Bool {
        try await ExperienceStore.at(dataRoot).claimAttentionBatch(batch, reader: reader)
    }

    package static func release(_ batch: Batch, reader: String, dataRoot: URL) async throws {
        try await ExperienceStore.at(dataRoot).releaseAttentionClaim(batch, reader: reader)
    }

    package static func retainVerdict(_ batch: Batch, reader: String, status: BatchEnd.Status,
                                      by evidence: Experience.Ref, dataRoot: URL) async throws {
        try await ExperienceStore.at(dataRoot).retainAttentionVerdict(batch, reader: reader,
            end: .init(deliveryID: batch.deliveryID, status: status, evidence: evidence))
    }

    public static func members(of batch: Batch, dataRoot: URL) async throws -> [Experience] {
        try await ExperienceStore.at(dataRoot).happenings(batch.members, on: batch.route)
    }

    package static func finish(_ batch: Batch, reader: String?, status: BatchEnd.Status, by evidence: Experience.Ref,
                               terminal: Experience? = nil, dataRoot: URL) async throws {
        try await ExperienceStore.at(dataRoot).finishAttention(batch.members, by: evidence,
            batch: batch, reader: reader, status: status, terminal: terminal)
    }

    public static func waiting(dataRoot: URL) async throws -> [Experience] {
        try await ExperienceStore.at(dataRoot).unweighedHappenings()
    }

    public static func weighed(_ id: String, dataRoot: URL) async throws -> Bool {
        !(try await ExperienceStore.at(dataRoot).details(.init(sources: [detailSource], subjects: [id], kinds: [weighKind], limit: 1))).isEmpty
    }

    package static func heard(_ id: String, dataRoot: URL) async throws -> JSONValue? {
        try await ExperienceStore.at(dataRoot).details(.init(sources: [detailSource], subjects: [id], kinds: [heardKind], limit: 1, newestFirst: true)).first
            .map { try JSONValue.parse($0.row) }
    }

    package static func unheard(since: Date?, at now: Date, dataRoot: URL) async throws -> [Experience] {
        try await ExperienceStore.at(dataRoot).unheardHappenings(since: since, horizon: now.addingTimeInterval(-horizon))
    }

    package static func sameSubject(_ earlier: Experience, _ current: Experience) -> Bool {
        guard let a = earlier.happening, let b = current.happening, earlier.id != current.id,
              let steering = earlier.steeredBy, steering == current.steeredBy else { return false }
        return a.kind == b.kind && a.subject == b.subject && a.door == b.door && a.route == b.route &&
            a.peers?.sorted() == b.peers?.sorted() && a.elevated?.sorted() == b.elevated?.sorted() && a.taskAccess == b.taskAccess
    }

    package static func previous(_ experience: Experience, worth: Double, said: JSONValue?) -> JSONValue {
        var fields: [String: JSONValue] = ["id": .string(experience.id), "at": .string(experience.at), "worth": .double(worth)]
        fields["signal"] = experience.happening?.signal.map(JSONValue.string)
        fields["mark"] = said?.objectValue?["mark"]
        return .object(fields)
    }

    public static func weighedWorth(_ id: String, dataRoot: URL) async throws -> (node: String, worth: Double)? {
        guard let detail = try await ExperienceStore.at(dataRoot).details(.init(sources: [detailSource], subjects: [id],
            kinds: [weighKind], limit: 1)).first else { return nil }
        let row: LandingRow
        do { row = try JSONDecoder().decode(LandingRow.self, from: detail.row) }
        catch { throw RecordError.malformedDetail(detail.seq, error.localizedDescription) }
        guard let node = row.node, let worth = row.weighed ?? row.worth, worth.isFinite, worth >= 0 else {
            throw RecordError.malformedDetail(detail.seq, "A landing requires its node and a finite, nonnegative worth")
        }
        return (node, worth)
    }

    public static func letGo(_ happenings: [Experience], reason: ObligationPhase.LetGo, dataRoot: URL) async {
        for experience in happenings {
            guard let destination = experience.happening?.destination, experience.owes[destination] != nil else { continue }
            await ExperienceStore.record(dataRoot, experience.id, [.append([.letGo(key: destination, reason: reason)], to: experience.id)]).value
        }
    }

    public enum RecordError: Error, LocalizedError {
        case malformedDetail(Int64, String)
        case malformedNodeDetail(Int64, String, String)
        case missingNode(String)
        case missingHappening(String)
        case missingReturnDigest(String)
        case missingMembership(String)

        public var errorDescription: String? {
            switch self {
            case .malformedDetail(let seq, let cause): "Attention detail \(seq) is unreadable: \(cause)."
            case .malformedNodeDetail(let seq, let node, let cause):
                "Attention detail \(seq) for \(node) is unreadable: \(cause). This node's drive remains unclaimed."
            case .missingNode(let node): "Attention node \(node) disappeared before its recorded crossing could be claimed."
            case .missingHappening(let id): "Attention's happening \(id) has no committed body; repair its experience record before attending it."
            case .missingReturnDigest(let id): "Attention's return \(id) reached the display limit with no digest of its full material; its receipt cannot be verified."
            case .missingMembership(let node):
                "Attention node \(node) has incomplete drive provenance; restore its named happenings before claiming its drive."
            }
        }
    }

    private struct LandingRow: Decodable {
        let node: String?
        let door: String?
        let worth: Double?
        let weighed: Double?
        let drive: Double?
        let happenings: [String]?
        let earlierDrive: EarlierDrive?
        let accounted: Bool?
    }

    private struct LandingNode: Decodable {
        let node: String
    }

    public struct EarlierDrive: Codable, Sendable {
        public var happenings: [String]
        public var fromBeforeRecord: Bool

        public var words: String {
            var lines = ["Earlier drive on this node."]
            if !happenings.isEmpty { lines.append("Earlier recorded happening references: " + happenings.joined(separator: ", ") + ".") }
            if fromBeforeRecord { lines.append("Some drive is from before this record; its happenings can no longer be named.") }
            return lines.joined(separator: " ")
        }
    }

    public struct Landed: Sendable {
        public let happenings: [Experience]
        public let earlierDrive: EarlierDrive?
        public let weighRows: [ExperienceStore.Detail]
    }

    @concurrent public static func landed(on node: String, dataRoot: URL) async throws -> Landed {
        let store = ExperienceStore.at(dataRoot)
        let record = try await store.attentionLanding(on: node)
        var ids: [String] = [], seen = Set<String>()
        var earlier: EarlierDrive?
        var rows: [ExperienceStore.Detail] = []
        if let boundary = record.boundary {
            let row: LandingRow
            do { row = try JSONDecoder().decode(LandingRow.self, from: boundary.row) }
            catch { throw RecordError.malformedNodeDetail(boundary.seq, node, error.localizedDescription) }
            guard row.accounted == true, let carried = row.happenings, carried.allSatisfy({ !$0.isEmpty }),
                  !carried.isEmpty || row.earlierDrive?.fromBeforeRecord == true else {
                throw RecordError.malformedNodeDetail(boundary.seq, node, "An ignition requires accounted: true and its recorded happening ids")
            }
            if let consumed = row.earlierDrive {
                guard consumed.happenings.allSatisfy({ !$0.isEmpty && carried.contains($0) }),
                      !consumed.happenings.isEmpty || consumed.fromBeforeRecord else {
                    throw RecordError.malformedNodeDetail(boundary.seq, node, "An ignition must include its earlier drive's named happenings")
                }
            }
        }
        for detail in record.after {
            if detail.kind == weighKind {
                let landing: LandingNode
                do { landing = try JSONDecoder().decode(LandingNode.self, from: detail.row) }
                catch { throw RecordError.malformedDetail(detail.seq, error.localizedDescription) }
                guard landing.node == node else { continue }
                let row: LandingRow
                do { row = try JSONDecoder().decode(LandingRow.self, from: detail.row) }
                catch { throw RecordError.malformedNodeDetail(detail.seq, node, error.localizedDescription) }
                guard let drive = row.drive, drive.isFinite, drive >= 0,
                      let worth = row.worth, worth.isFinite, worth >= 0 else {
                    throw RecordError.malformedNodeDetail(detail.seq, node, "A landing requires finite, nonnegative drive and worth")
                }
                if ids.isEmpty, earlier == nil, drive > worth { throw RecordError.missingMembership(node) }
                rows.append(detail)
                if seen.insert(detail.subject).inserted { ids.append(detail.subject) }
            } else {
                let row: LandingRow
                do { row = try JSONDecoder().decode(LandingRow.self, from: detail.row) }
                catch { throw RecordError.malformedNodeDetail(detail.seq, node, error.localizedDescription) }
                guard let carried = row.happenings, carried.allSatisfy({ !$0.isEmpty }),
                      !carried.isEmpty || row.earlierDrive != nil else {
                    throw RecordError.malformedNodeDetail(detail.seq, node, "A return requires its recorded happening ids")
                }
                for id in carried where seen.insert(id).inserted { ids.append(id) }
                if let returned = row.earlierDrive {
                    guard returned.happenings.allSatisfy({ !$0.isEmpty }), !returned.happenings.isEmpty || returned.fromBeforeRecord else {
                        throw RecordError.malformedNodeDetail(detail.seq, node, "A return's earlier drive requires named happenings or an explicit record gap")
                    }
                    if var combined = earlier {
                        for id in returned.happenings where !combined.happenings.contains(id) { combined.happenings.append(id) }
                        combined.fromBeforeRecord = combined.fromBeforeRecord || returned.fromBeforeRecord
                        earlier = combined
                    } else { earlier = returned }
                }
            }
        }
        guard !ids.isEmpty || earlier != nil else { throw RecordError.missingMembership(node) }
        let found = try await store.happenings(ids)
        let fresh = Set(rows.map(\.subject))
        let returned = seen.union(earlier?.happenings ?? []).subtracting(fresh)
        if !returned.isEmpty {
            let before = record.through + 1
            rows += try await store.reading { db in try ExperienceStore.weighRows(Array(returned), before: before, in: db) }
            rows.sort { $0.seq < $1.seq }
        }
        return Landed(happenings: found, earlierDrive: earlier, weighRows: rows)
    }

    public static func contributingDoors(_ happenings: [String], dataRoot: URL) async throws -> [String: String] {
        guard !happenings.isEmpty else { return [:] }
        var carried: [String: String] = [:]
        for detail in try await ExperienceStore.at(dataRoot).details(.init(sources: [detailSource], subjects: Array(Set(happenings)), kinds: [weighKind])) {
            let row: LandingRow
            do { row = try JSONDecoder().decode(LandingRow.self, from: detail.row) }
            catch { throw RecordError.malformedDetail(detail.seq, error.localizedDescription) }
            guard let worth = row.worth, worth.isFinite, worth > 0 else { continue }
            guard let door = row.door, !door.isEmpty else {
                throw RecordError.malformedDetail(detail.seq, "A landing with positive worth requires the door it came through")
            }
            carried[detail.subject] = door
        }
        return carried
    }

    package static func thoughtEvidence(kind: String, doors: Set<String>,
                                       dataRoot: URL, now: Date = Date()) async throws -> (doors: [String], thoughts: [Experience], unreadable: Int) {
        let history = try await thoughtHistory(dataRoot: dataRoot, now: now)
        let prior = history.experiences.filter { $0.thought?.kind == kind && $0.outcome?.thought?.isEvidence == true }
        var toRead: [String] = []
        for experience in prior {
            if let thought = experience.thought, thought.contributingDoors == nil { toRead += thought.happenings }
        }
        let carried = try await contributingDoors(toRead, dataRoot: dataRoot)
        let matching = prior.filter { experience in
            guard let thought = experience.thought else { return false }
            if let saved = thought.contributingDoors { return doors.allSatisfy { saved.contains($0) } }
            return doors.allSatisfy { required in thought.happenings.contains { carried[$0] == required } }
        }
        return (doors.sorted(), matching, history.unreadable.count)
    }

    public static func thoughts(dataRoot: URL, now: Date = Date()) async throws -> [Experience] {
        try await thoughtHistory(dataRoot: dataRoot, now: now).experiences
    }

    package static func thoughtHistory(dataRoot: URL, now: Date = Date()) async throws -> ExperienceStore.Folded {
        let read = try await ExperienceStore.at(dataRoot).born(kinds: [.thought], after: now.addingTimeInterval(-horizon), limit: thoughtRecordLimit)
        for row in read.unreadable { log("Thought read failed: %@", row.words) }
        return read
    }

    public static func note(_ kind: String, subject: String, row: Data, once: String? = nil, dataRoot: URL) async throws {
        try await ExperienceStore.at(dataRoot).note([.init(source: detailSource, at: Date(), subject: subject, kind: kind, row: row, once: once)])
    }

    package static func outcome(turnID: String, startedAt: Date, dataRoot: URL, withheld: Bool) async throws -> Thought.Outcome {
        let store = ExperienceStore.at(dataRoot)
        await store.drained()
        let acts = try await store.acts(causedBy: turnID, bornAfter: startedAt.addingTimeInterval(-1))
        if acts.contains(where: { $0.outcome?.effects == .occurred }) { return .hit }
        return withheld ? .withheld : .empty
    }
}
