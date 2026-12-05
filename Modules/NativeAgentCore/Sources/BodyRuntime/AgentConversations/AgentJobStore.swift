import Foundation
import Darwin
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJobStore.swift` | Locked and checked job persistence, report storage and retention. |

public struct AgentJobStore: Sendable {
    public let fileURL: URL
    static let retained = 256
    private static let readable = 16 * 1024 * 1024

    public struct Failure: Error, LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    public init(dataRoot: URL) { fileURL = dataRoot.appendingPathComponent("agents/jobs.json") }

    private var files: URL { fileURL.deletingLastPathComponent().appendingPathComponent("jobs", isDirectory: true) }

    func reportURL(_ id: String, _ digest: String) -> URL { files.appendingPathComponent(id + "." + digest + ".report.md") }

    /// The whole report, on disk under its digest before the record that names it.
    func saveReport(_ text: String, for id: String) throws -> String {
        let data = Data(text.utf8), digest = SHA256Hex.of(data)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try SwiftNativePersistenceCore.writeDataAtomicDurable(data, to: reportURL(id, digest))
        return digest
    }

    func wholeReport(_ job: AgentJob) throws -> String? {
        guard let digest = job.report?.whole else { return nil }
        guard digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let data = try Data(contentsOf: reportURL(job.id, digest))
        guard SHA256Hex.of(data) == digest else { throw CocoaError(.fileReadCorruptFile) }
        return String(decoding: data, as: UTF8.self)
    }

    func glances() throws -> [AgentScreen.JobGlance] {
        try jobs().sorted { $0.startedAt > $1.startedAt }.map { job in
            AgentScreen.JobGlance(id: job.id, agent: job.agent, name: job.name, own: job.isOwn, state: job.state.rawValue,
                working: !job.state.isTerminal, brief: job.brief, desk: job.desk, at: job.startedAt)
        }
    }

    public func jobs() throws -> [AgentJob] { try locked { try load() } }

    public func job(_ id: String) throws -> AgentJob {
        guard let job = try jobs().first(where: { $0.id == id }) else {
            throw Failure(message: "No job is called \(id). agent.contacts lists who you can give work to.")
        }
        return job
    }

    func insert(_ job: AgentJob) throws {
        try locked {
            var rows = try load()
            guard !rows.contains(where: { $0.id == job.id }) else { throw Failure(message: "Job \(job.id) already exists; nothing was started.") }
            rows.append(job)
            while rows.count > Self.retained, let oldest = rows.indices.filter({ rows[$0].state.isTerminal })
                .min(by: { rows[$0].updatedAt < rows[$1].updatedAt }) { rows.remove(at: oldest) }
            guard rows.count <= Self.retained else {
                throw Failure(message: "\(Self.retained) jobs are still running; stop or finish one before giving another. Nothing was started.")
            }
            try save(rows)
            retireFiles(keeping: Set(rows.map(\.id)))
        }
    }

    /// A job's files go once the job has left the durable record; whatever a crash or a failed removal left is taken the next time.
    private func retireFiles(keeping live: Set<String>) {
        guard (try? FileManager.default.attributesOfItem(atPath: files.path)[.type]) as? FileAttributeType == .typeDirectory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: files.path) else { return }
        for name in names {
            let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard let id = parts.first, AgentJob.isID(id), !live.contains(id),
                  parts == [id, "patch"] || (parts.count == 4 && parts[1].utf8.count == 64 && parts[2...] == ["report", "md"]) else { continue }
            _ = unlink(files.appendingPathComponent(name).path)
        }
    }

    /// The job's own commission, removed only when its door refused before anything ran.
    func withdraw(_ id: String) throws {
        try locked {
            var rows = try load()
            rows.removeAll { $0.id == id && $0.state == .working && $0.session == nil }
            try save(rows)
        }
    }

    @discardableResult
    func update(_ id: String, _ change: (inout AgentJob) throws -> Void) throws -> AgentJob {
        try locked {
            var rows = try load()
            guard let i = rows.firstIndex(where: { $0.id == id }) else { throw Failure(message: "Job \(id) is no longer in \(fileURL.path).") }
            let before = rows[i]
            try change(&rows[i])
            guard rows[i] != before else { return rows[i] }
            rows[i].updatedAt = Date()
            if rows[i].state.isTerminal, rows[i].endedAt == nil { rows[i].endedAt = rows[i].updatedAt }
            try save(rows)
            return rows[i]
        }
    }

    private func locked<T>(_ work: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        return try CredentialFileLock.withLock(fileURL, work)
    }

    /// Work of an earlier life of this data root reads stopped (restored); only current-life work resumes.
    private func load() throws -> [AgentJob] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        guard data.count <= Self.readable else { throw Failure(message: "\(fileURL.path) is too large to read safely; it was left as it is.") }
        var rows = try JSONDecoder().decode([AgentJob].self, from: data)
        guard Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({ AgentJob.isID($0.id) }) else {
            throw Failure(message: "\(fileURL.path) has a damaged job identity; it was left as it is. Repair it before giving another job.")
        }
        let life = try DataRootLife.current(in: fileURL.deletingLastPathComponent().deletingLastPathComponent())
        for i in rows.indices where !rows[i].state.isTerminal && DataRootLife.life(of: rows[i].lifeID) != life {
            rows[i].state = .stopped
            rows[i].restored = true
            rows[i].detail = "Stopped (restored): this job ran in an earlier life of this data root. Its session is not resumed."
        }
        return rows
    }

    private func save(_ rows: [AgentJob]) throws {
        let data = try JSONEncoder().encode(rows)
        guard data.count <= Self.readable else { throw Failure(message: "Saving would make \(fileURL.path) too large to read; nothing was saved.") }
        try SwiftNativePersistenceCore.writeDataAtomicDurable(data, to: fileURL)
    }
}
