import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `ContextFedRecord.swift` | Publish fed-context evidence in order by data root and session |

public enum ContextFedRecord {
    final class Publication: Sendable {
        let sessionId: String
        let dataRoot: URL
        let at = Date()
        let id = UUID()
        var key: String { ContextFedRecord.key(sessionId: sessionId, dataRoot: dataRoot) }
        init(sessionId: String, dataRoot: URL) {
            self.sessionId = sessionId
            self.dataRoot = dataRoot
        }
    }
    private struct PublicationStatus: Codable {
        let id: UUID
        var failure: String?
    }
    private struct State {
        var pending: [String: Publication] = [:]
        var unrecordedFailures: [String: String] = [:]
    }
    private static let state = Mutex(State())

    private static func key(sessionId: String, dataRoot: URL) -> String {
        dataRoot.standardizedFileURL.path + "\u{1F}" + sessionId
    }

    static func begin(sessionId: String, dataRoot: URL) -> Publication {
        let publication = Publication(sessionId: sessionId, dataRoot: dataRoot)
        state.withLock { $0.pending[publication.key] = publication }
        return publication
    }

    public enum ReadResult: Sendable {
        case missing
        case loaded(Record, publicationIssue: String?)
        case unavailable(String)
    }
    public struct Record: Codable, Sendable {
        public let at: Date
        public let surface: String
        public let fed: String
        public let brief: String
        fileprivate let publicationId: UUID?
    }

    public static func url(sessionId: String, dataRoot: URL) -> URL? {
        guard let safe = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return nil }
        return dataRoot.appendingPathComponent("diagnostics/fed", isDirectory: true)
            .appendingPathComponent(safe + ".json")
    }

    private static func statusURL(for record: URL, dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("diagnostics/fed-publications", isDirectory: true)
            .appendingPathComponent(record.lastPathComponent)
    }

    static func save(publication: Publication, surface: String, fed: String, brief: String) throws -> Bool {
        try state.withLock { state in
            let key = publication.key
            guard state.pending[key] === publication else { return false }
            defer { state.pending.removeValue(forKey: key) }
            guard let url = url(sessionId: publication.sessionId, dataRoot: publication.dataRoot) else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            let statusURL = statusURL(for: url, dataRoot: publication.dataRoot)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            var status = PublicationStatus(id: publication.id, failure: nil)
            do {
                try DurableFiles.writeDataAtomicDurable(encoder.encode(status), to: statusURL)
                state.unrecordedFailures[key] = nil
            } catch {
                state.unrecordedFailures[key] = "The latest context save could not be recorded at \(statusURL.path): \(error.localizedDescription)"
                throw error
            }
            do {
                let record = Record(at: publication.at, surface: surface, fed: fed, brief: brief, publicationId: publication.id)
                let data = try encoder.encode(record)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                return true
            } catch {
                status.failure = error.localizedDescription
                do {
                    try DurableFiles.writeDataAtomicDurable(encoder.encode(status), to: statusURL)
                } catch let statusError {
                    state.unrecordedFailures[key] = "The latest context save failed: \(error.localizedDescription). Repair \(url.path)."
                    throw ToolFailureError("Context save failed: \(error.localizedDescription). Publication detail could not be saved: "
                        + statusError.localizedDescription, effects: .none, owner: statusURL.path, recovery: .repair)
                }
                throw error
            }
        }
    }

    public static func load(sessionId: String, dataRoot: URL) -> ReadResult {
        guard let url = url(sessionId: sessionId, dataRoot: dataRoot) else {
            return .unavailable("Invalid conversation identity; no context file was read.")
        }
        return state.withLock { state in
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let record: Record?
            do { record = try read(Record.self, at: url, decoder: decoder) }
            catch { return .unavailable("\(url.path): \(error.localizedDescription) Repair this saved context record.") }

            let statusPath = statusURL(for: url, dataRoot: dataRoot)
            let issue: String?
            do {
                let status = try read(PublicationStatus.self, at: statusPath, decoder: decoder)
                if let failure = status?.failure {
                    issue = "The latest context save failed: \(failure). Repair \(url.path)."
                } else if status?.id != record?.publicationId {
                    issue = "The latest context save could not be confirmed. Check \(url.path) and \(statusPath.path)."
                } else {
                    issue = nil
                }
            } catch {
                issue = "The latest context publication status could not be read at \(statusPath.path): \(error.localizedDescription)"
            }
            let publicationIssue = state.unrecordedFailures[key(sessionId: sessionId, dataRoot: dataRoot)] ?? issue
            if let record { return .loaded(record, publicationIssue: publicationIssue) }
            if let publicationIssue { return .unavailable(publicationIssue) }
            return .missing
        }
    }

    private static func read<T: Decodable>(_ type: T.Type, at url: URL, decoder: JSONDecoder) throws -> T? {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        return try decoder.decode(type, from: data)
    }
}
