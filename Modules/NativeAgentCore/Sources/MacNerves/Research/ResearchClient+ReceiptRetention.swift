import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `ResearchClient+ReceiptRetention.swift` | Checked receipt retention preserves completed fetches |

extension ResearchClient {

    func makeURL(base: String, path: String, query: [(String, String)]) -> URL? {
        var comps = URLComponents(string: base + path)
        comps?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return comps?.url
    }

    static let receiptRetentionLimit = 200

    private struct RetentionState: Sendable {
        var pass: UUID?
        var running = false
        var completed = false
        var error: String?
    }

    private static let aging = Mutex<[String: RetentionState]>([:])

    nonisolated static func receiptRetentionFailure(in directory: URL) -> JSONValue? {
        aging.withLock { states in
            guard let error = states[directory.path]?.error else { return nil }
            return .object([
                "status": .string("failed"),
                "error": .string(error),
                "remedy": .string("""
                    Check receipt file metadata and write access in \(directory.path). The next fetch requests a new retention pass; the completed fetch is \
                    still valid.
                    """),
            ])
        }
    }

    nonisolated func pruneReceiptsIfNeeded() {
        let receiptsDir = receiptsDir
        let pass = UUID()
        guard Self.aging.withLock({ states in
            var state = states[receiptsDir.path] ?? RetentionState()
            guard !state.running else { return false }
            state.pass = pass
            state.running = true
            state.completed = false
            states[receiptsDir.path] = state
            return true
        }) else { return }
        Task {
            do {
                try await VolumeIO.run(onFinish: {
                    Self.aging.withLock { $0[receiptsDir.path]?.running = false }
                }) {
                    do {
                        try Self.pruneReceipts(in: receiptsDir)
                        Self.aging.withLock { states in
                            states[receiptsDir.path]?.completed = true
                            states[receiptsDir.path]?.error = nil
                        }
                    } catch {
                        Self.recordRetentionFailure(error, directory: receiptsDir, pass: pass)
                        throw error
                    }
                }
            } catch {
                Self.recordRetentionFailure(error, directory: receiptsDir, pass: pass, onlyIfUnfinished: true)
            }
        }
    }

    private nonisolated static func recordRetentionFailure(_ error: Error, directory: URL, pass: UUID, onlyIfUnfinished: Bool = false) {
        let detail = error.localizedDescription
        let recorded = aging.withLock { states in
            guard var state = states[directory.path], state.pass == pass, !onlyIfUnfinished || !state.completed else { return false }
            state.error = detail
            if !onlyIfUnfinished { state.completed = true }
            states[directory.path] = state
            return true
        }
        if recorded {
            NSLog("""
                [Research.retention] %@: %@. Completed fetch preserved; repair receipt metadata/access before the next retention pass.
                """, directory.path, detail)
        }
    }

    private static func pruneReceipts(in receiptsDir: URL) throws {
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(
            at: receiptsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        var receipts: [(url: URL, modified: Date)] = []
        for url in entries {
            let name = url.lastPathComponent
            guard name.hasSuffix(".json") else { continue }
            let stem = String(name.dropLast(".json".count))
            let isReceipt = stem.hasPrefix("source-") || UUID(uuidString: stem) != nil
            guard isReceipt else { continue }
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values.isRegularFile == true, let modified = values.contentModificationDate else {
                throw ResearchClientError.malformedResponse("Receipt metadata is unavailable at \(url.path); retention did not choose an age for it.")
            }
            receipts.append((url, modified))
        }
        guard receipts.count > Self.receiptRetentionLimit else { return }
        receipts.sort { $0.modified == $1.modified ? $0.url.path < $1.url.path : $0.modified > $1.modified }
        for victim in receipts.dropFirst(Self.receiptRetentionLimit) {
            try fm.removeItem(at: victim.url)
        }
    }
}

extension ResearchClient {
    func receiptURL(_ id: String) -> URL {
        receiptsDir.appendingPathComponent("source-\(id).json")
    }

    package func retainedPage(_ id: String, turn: Turn) throws -> ResearchFetchRecord {
        try Task.checkCancellation()
        let gone = ToolFailureError("I no longer have that HTTP receipt in this turn. A URL starts a fresh read.",
            effects: .none, code: "web_receipt_unavailable")
        guard let stamp = turn.webReceipt(id) else { throw gone }
        let data: Data
        do {
            let file = try DurableFiles.openRegularFeed(receiptURL(id))
            data = try file.read(upToCount: stamp.bytes + 1) ?? Data()
        } catch let error as CocoaError where error.isFileAbsent {
            throw gone
        } catch {
            throw ToolFailureError("I couldn’t read the HTTP receipt. " + error.localizedDescription,
                effects: .none, code: "web_receipt_unreadable")
        }
        try Task.checkCancellation()
        guard data.count == stamp.bytes, SHA256Hex.of(data) == stamp.digest,
              case .object(var fields) = try JSONValue.parse(data),
              fields.removeValue(forKey: "id") == .string(id),
              case .string(let url)? = fields.removeValue(forKey: "url"),
              case .string(let text)? = fields.removeValue(forKey: "text"),
              case .string(let created)? = fields.removeValue(forKey: "createdAt") else {
            throw ToolFailureError("The saved HTTP receipt changed. I can’t verify this edition.",
                effects: .none, code: "web_receipt_changed")
        }
        let coverage = fields.removeValue(forKey: "coverage")
        let receipt = fields.removeValue(forKey: "source_receipt")
        let title = fields.removeValue(forKey: "title")?.stringValue
        return ResearchFetchRecord(id: id, url: url, text: text, createdAt: created, verdict: fields,
            retentionDirectory: receiptsDir, coverage: coverage, sourceReceipt: receipt, title: title)
    }
}
