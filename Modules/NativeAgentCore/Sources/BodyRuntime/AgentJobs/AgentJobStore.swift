import Foundation
import Darwin
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `AgentJobStore.swift` | Locked job persistence, report storage, the reservation and acceptance of a followed ending, exact return confirmation, reopening and retention that keeps a job whose files are undecided. |

public struct AgentJobStore: Sendable {
    public let fileURL: URL
    private static let saved = StampedMemo<URL, [AgentJob]?>(capacity: 4)
    static let retained = 256
    static let readable = 16 * 1024 * 1024

    public struct Failure: Error, LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    public init(dataRoot: URL) { fileURL = dataRoot.appendingPathComponent("agents/jobs.json") }

    private var files: URL { fileURL.deletingLastPathComponent().appendingPathComponent("jobs", isDirectory: true) }

    func reportURL(_ id: String, _ digest: String) -> URL { files.appendingPathComponent(id + "." + digest + ".report.md") }

    func saveReport(_ text: String, for id: String) throws -> String {
        let data = Data(text.utf8), digest = SHA256Hex.of(data)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try DurableFiles.writeDataAtomicDurable(data, to: reportURL(id, digest))
        return digest
    }

    func wholeReport(_ job: AgentJob, report: AgentJob.Report? = nil) throws -> String? {
        guard let digest = (report ?? job.report)?.whole else { return nil }
        guard Self.isDigest(digest) else { throw CocoaError(.fileReadCorruptFile) }
        let data = try Data(contentsOf: reportURL(job.id, digest))
        guard SHA256Hex.of(data) == digest else { throw CocoaError(.fileReadCorruptFile) }
        return String(decoding: data, as: UTF8.self)
    }

    private static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func glances() throws -> [AgentScreen.JobGlance] {
        try jobs().map(AgentScreen.JobGlance.init).sorted {
            ($0.state == .needsYou ? 1 : 0, $0.at) > ($1.state == .needsYou ? 1 : 0, $1.at)
        }
    }

    public func jobs() throws -> [AgentJob] { try locked { try load() } }

    public func job(_ id: String) throws -> AgentJob {
        guard let job = try jobs().first(where: { $0.id == id }) else {
            throw Failure(message: "No job is called \(id). agent.contacts lists who you can give work to.")
        }
        return job
    }

    func insert(_ job: AgentJob) async throws {
        let before = try jobs()
        var settled: [String: String] = [:]
        if before.count >= Self.retained {
            let open: Set<String>
            do {
                open = Set(try await Attention.owed(dataRoot: fileURL.deletingLastPathComponent().deletingLastPathComponent())
                    .compactMap { $0.happening?.subject })
            } catch {
                throw Failure(message: """
                    \(Self.retained) jobs are kept and none was retired to make room, because which ended jobs still have a return \
                    open in Attention could not be read: \(error.localizedDescription)
                    """)
            }
            for job in before where job.state.isTerminal && !job.holdsFiles && job.judgment != nil && job.returnOwed != true && !open.contains("job:" + job.id) {
                settled[job.id] = job.returnOnce
            }
        }
        try locked {
            var rows = try load()
            guard !rows.contains(where: { $0.id == job.id }) else { throw Failure(message: "Job \(job.id) already exists; nothing was started.") }
            if let session = job.codexThread ?? job.send?.session,
               let active = rows.first(where: { !$0.state.isTerminal && ($0.session == session || $0.codexThread == session
                   || (job.codexThread != nil && $0.send?.session == session)) }) {
                throw Failure(message: "Session \(session) already has job \(active.id). Read or stop that job first.")
            }
            if job.send != nil, rows.filter({ $0.send != nil && !$0.state.isTerminal }).count >= 16 {
                throw Failure(message: "There are already 16 live sends. Read or cancel a job first.")
            }
            if let follows = job.follows {
                guard let prior = rows.first(where: { $0.id == follows.job }), prior.returnOnce == follows.ending, prior.judgment == nil,
                      follows.attempt == nil || prior.attempt?.id == follows.attempt else {
                    throw Failure(message: "The ending this continues changed or was judged. Read \(follows.job) before continuing it.")
                }
                if let other = rows.first(where: { $0.follows?.ending == follows.ending && $0.judgment == nil }) {
                    throw Failure(message: "Job \(other.id) already continues that ending. Read it before sending another.")
                }
            }
            rows.append(job)
            while rows.count > Self.retained, let oldest = rows.indices.filter({
                rows[$0].state.isTerminal && !rows[$0].holdsFiles && rows[$0].returnOwed != true && settled[rows[$0].id] == rows[$0].returnOnce })
                .min(by: { rows[$0].updatedAt < rows[$1].updatedAt }) { rows.remove(at: oldest) }
            guard rows.count <= Self.retained else {
                throw Failure(message: "\(Self.retained) jobs are running, awaiting return, not yet judged, or hold files neither applied nor discarded. Nothing was started.")
            }
            try save(rows)
            retireFiles(keeping: Set(rows.map(\.id)))
        }
    }

    private func retireFiles(keeping live: Set<String>) {
        guard (try? FileManager.default.attributesOfItem(atPath: files.path)[.type]) as? FileAttributeType == .typeDirectory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: files.path) else { return }
        for name in names {
            let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard let id = parts.first, AgentJob.isID(id), !live.contains(id),
                  parts == [id, "patch"] || (parts.count == 4 && parts[1].utf8.count == 64 && parts[2...] == ["report", "md"]) else { continue }
            _ = unsafe unlink(files.appendingPathComponent(name).path)
        }
    }

    func withdraw(_ id: String) throws {
        let removed: AgentJob? = try locked {
            var rows = try load()
            guard let index = rows.firstIndex(where: { $0.id == id && $0.state == .working && ($0.attempt?.sent == nil || $0.send != nil) }),
                  rows[index].messageStanding?.heard != true else { return nil }
            let row = rows.remove(at: index)
            try save(rows)
            return row
        }
        if let removed, !removed.isOwn, let session = removed.commission.session { AgentMessageStanding.Moved.post(session) }
    }

    @discardableResult
    func update(_ id: String, _ change: (inout AgentJob) throws -> Void) throws -> AgentJob {
        var notify: String?
        let updated: AgentJob = try locked {
            var rows = try load()
            guard let i = rows.firstIndex(where: { $0.id == id }) else { throw Failure(message: "Job \(id) is no longer in \(fileURL.path).") }
            let before = rows[i]
            try change(&rows[i])
            guard rows[i] != before else { return rows[i] }
            rows[i].updatedAt = Date()
            if rows[i].state.isTerminal, rows[i].endedAt == nil { rows[i].endedAt = rows[i].updatedAt }
            try save(rows)
            if let session = rows[i].messageSession, !rows[i].isOwn,
               before.messageStanding != rows[i].messageStanding || before.messageID != rows[i].messageID {
                notify = session
            }
            return rows[i]
        }
        if let notify { AgentMessageStanding.Moved.post(notify) }
        return updated
    }

    func reopen(_ id: String, _ change: (inout AgentJob) throws -> Bool) throws -> AgentJob? {
        try locked {
            var rows = try load()
            guard let i = rows.firstIndex(where: { $0.id == id }) else { throw Failure(message: "Job \(id) is no longer in \(fileURL.path).") }
            let superseded = rows[i].report?.whole
            guard try change(&rows[i]) else { return nil }
            rows[i].updatedAt = Date()
            try save(rows)
            if let superseded, Self.isDigest(superseded), rows[i].report?.whole != superseded,
               rows[i].attempt?.background?.findings?.values.contains(where: { $0.report.whole == superseded }) != true,
               rows[i].earlier?.contains(where: { $0.report?.whole == superseded }) != true {
                _ = unsafe unlink(reportURL(id, superseded).path)
            }
            return rows[i]
        }
    }

    func finish(_ id: String, told: Bool, _ change: (inout AgentJob) -> Void) throws -> AgentJob? {
        var owesReturn = false
        let job = try update(id) {
            guard !$0.state.isTerminal else { return }
            change(&$0)
            if $0.state.isTerminal {
                $0.returnOwed = true
                $0.returnTold = told ? true : nil
                owesReturn = true
            }
        }
        return owesReturn ? job : nil
    }

    func acceptFollowed(by id: String) throws -> AgentJob? {
        try locked {
            var rows = try load()
            guard let follows = rows.first(where: { $0.id == id })?.follows,
                  let i = rows.firstIndex(where: { $0.id == follows.job }),
                  rows[i].returnOnce == follows.ending, rows[i].judgment == nil,
                  follows.attempt == nil || rows[i].attempt?.id == follows.attempt else { return nil }
            try rows[i].judge(.continued, once: follows.ending, session: follows.session, evidence: id, steering: follows.steering)
            rows[i].updatedAt = Date()
            try save(rows)
            return rows[i]
        }
    }

    func receive(_ endings: [String: String], in session: String) throws {
        try locked {
            var rows = try load()
            var changed = false
            for i in rows.indices {
                let job = rows[i]
                guard let once = endings[job.id], job.isOwn, job.state.isTerminal, job.returnOnce == once,
                      WorkConversation.gave(job, in: session), job.receivedIn == nil else { continue }
                rows[i].receivedIn = session
                rows[i].updatedAt = Date()
                if job.endedAt == nil { rows[i].endedAt = rows[i].updatedAt }
                changed = true
            }
            if changed { try save(rows) }
        }
    }

    func confirmReturn(_ id: String, once: String) throws {
        try locked {
            var rows = try load()
            guard let i = rows.firstIndex(where: { $0.id == id && $0.returnOwed == true && $0.returnOnce == once }) else { return }
            rows[i].returnOwed = nil
            rows[i].returnTold = nil
            try save(rows)
        }
    }

    func locked<T>(_ work: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        return try CredentialFileLock.withLock(fileURL, work)
    }

    func savedBytes() throws -> Data? {
        do { return try Data(contentsOf: fileURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    func decodeJobs(_ data: Data) throws -> [AgentJob] {
        guard data.count <= Self.readable else { throw Failure(message: "\(fileURL.path) is too large to read safely; it was left as it is.") }
        let rows = try JSONDecoder().decode([AgentJob].self, from: data)
        guard Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({ AgentJob.isID($0.id) }) else {
            throw Failure(message: "Saved jobs contain an invalid or duplicate job identity.")
        }
        guard rows.contains(where: { $0.attempt == nil }) else { return rows }
        return zip(rows, try JSONDecoder().decode([AgentJob.Before].self, from: data)).map { $0.carrying($1) }
    }

    private func load() throws -> [AgentJob] {
        var rows: [AgentJob]
        do {
            let stored = try Self.saved.value(for: fileURL, stamps: { [SnapshotTailOpLog.fileStamp(fileURL)] }) {
                try savedBytes().map(decodeJobs)
            }
            guard let stored else { return [] }
            rows = stored
        } catch { throw repairFailure(error) }
        let life = try DataRootLife.current(in: fileURL.deletingLastPathComponent().deletingLastPathComponent())
        for i in rows.indices where DataRootLife.life(of: rows[i].lifeID) != life {
            rows[i].returnOwed = nil
            rows[i].restored = true
            guard !rows[i].state.isTerminal else { continue }
            rows[i].state = .stopped
            rows[i].say(.detail, "Stopped (restored): this job ran in an earlier life of this data root. Its session is not resumed.")
        }
        return rows
    }

    func save(_ rows: [AgentJob]) throws {
        let data = try JSONEncoder().encode(rows)
        guard data.count <= Self.readable else { throw Failure(message: "Saving would make \(fileURL.path) too large to read; nothing was saved.") }
        try DurableFiles.writeDataAtomicDurable(data, to: fileURL)
    }
}
