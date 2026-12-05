import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `ContextFedRecord.swift` | Publish fed-context evidence in order by data root and session |

/// Retain public dynamic context and the turn brief for the composer; private held choices remain with scratch.
/// The trace keeps only its bounded preview.
public enum ContextFedRecord {
    /// Reserved synchronously at dispatch admission, before bookkeeping escapes.
    /// Identity orders publications without assuming task scheduling or wall clocks.
    final class Publication: Sendable {
        let sessionId: String
        let dataRoot: URL
        let at = Date()
        var key: String { ContextFedRecord.key(sessionId: sessionId, dataRoot: dataRoot) }
        init(sessionId: String, dataRoot: URL) {
            self.sessionId = sessionId
            self.dataRoot = dataRoot
        }
    }
    private struct State {
        var pending: [String: Publication] = [:]
        var writeFailures: [String: String] = [:]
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
        case loaded(Record)
        case unavailable(String)
    }
    public struct Record: Codable, Sendable {
        public let at: Date
        public let surface: String
        public let fed: String
        public let brief: String
    }

    public static func url(sessionId: String, dataRoot: URL) -> URL? {
        guard let safe = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return nil }
        return dataRoot.appendingPathComponent("diagnostics/fed", isDirectory: true)
            .appendingPathComponent(safe + ".json")
    }

    static func save(publication: Publication, surface: String, fed: String, brief: String) throws -> Bool {
        try state.withLock { state in
            guard state.pending[publication.key] === publication else { return false }
            defer { state.pending.removeValue(forKey: publication.key) }
            do {
                guard let url = url(sessionId: publication.sessionId, dataRoot: publication.dataRoot) else {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                let record = Record(at: publication.at, surface: surface, fed: fed, brief: brief)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(record)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                state.writeFailures[publication.key] = nil
                return true
            } catch {
                state.writeFailures[publication.key] = error.localizedDescription
                throw error
            }
        }
    }

    public static func load(sessionId: String, dataRoot: URL) -> ReadResult {
        guard let url = url(sessionId: sessionId, dataRoot: dataRoot) else {
            return .unavailable("Invalid conversation identity; no context file was read.")
        }
        if let failure = state.withLock({ $0.writeFailures[key(sessionId: sessionId, dataRoot: dataRoot)] }) {
            return .unavailable("The latest context save failed: \(failure). Repair \(url.path); any previous saved record was preserved.")
        }
        do {
            let data: Data
            do { data = try Data(contentsOf: url) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .missing }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return .loaded(try decoder.decode(Record.self, from: data))
        } catch {
            return .unavailable("\(url.path): \(error.localizedDescription) Repair this saved context record; its bytes have been preserved.")
        }
    }
}
