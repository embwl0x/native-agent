import SenseCore
import Foundation
import Darwin
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore

// Blueprint: | `UserEye.swift` | A revision the user made of the agent's words is held for its next turn in that conversation as one line in its inner stream. Only the revision shown is stamped on provider acceptance |

public enum UserEye {
    public struct Revision: Codable, Equatable, Sendable {
        public let id: String
        public let message: String
        public let hers: String
        public let theirs: String
        public let at: Date
        public var deliveredAt: Date?

        public init(message: String, hers: String, theirs: String, at: Date = Date(), deliveredAt: Date? = nil) {
            id = UUID().uuidString
            self.message = message
            self.hers = hers
            self.theirs = theirs
            self.at = at
            self.deliveredAt = deliveredAt
        }
    }

    static func url(dataRoot: URL, sessionID: String) -> URL? {
        NativeAgentChatSessionID.normalizedPathComponent(sessionID).map {
            dataRoot.appendingPathComponent("mind/eye", isDirectory: true).appendingPathComponent($0 + ".json")
        }
    }

    public static func hold(_ revision: Revision, dataRoot: URL, sessionID: String) throws {
        guard let url = url(dataRoot: dataRoot, sessionID: sessionID) else {
            throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSLocalizedDescriptionKey: "The revision has an invalid conversation identity."])
        }
        try CredentialFileLock.withLock(url) {
            try save(revision, to: url)
            let evidence = Experience.Ref(source: "mind/eye", id: sessionID)
            RepairOwed.settle(dataRoot, operation: readOperation, evidence: evidence)
            RepairOwed.settle(dataRoot, operation: releaseOperation(sessionID), evidence: evidence)
        }
    }

    private static func save(_ revision: Revision, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try DurableFiles.writeDataAtomicDurable(encoder.encode(revision), to: url)
    }

    public static let readOperation = "user.eye.read"

    private static func releaseOperation(_ sessionID: String) -> String { "user.eye.release:" + sessionID }

    public static func release(_ revision: Revision, dataRoot: URL, sessionID: String) {
        guard let url = url(dataRoot: dataRoot, sessionID: sessionID) else { return }
        let operation = releaseOperation(sessionID)
        do {
            try CredentialFileLock.withLock(url) {
                if let held = try load(url) {
                    guard held.id == revision.id else { return }
                    try FileManager.default.removeItem(at: url)
                }
                RepairOwed.settle(dataRoot, operation: operation, evidence: .init(source: "mind/eye", id: sessionID))
            }
        } catch {
            RepairOwed.owe(dataRoot, id: "user-eye-release:" + revision.id, kind: .run, operation: operation, owner: "mind/eye",
                words: "The revision could not be released after the send was refused or failed: \(error.localizedDescription).",
                lever: "Check the conversation's revision file and its lock under mind/eye.")
        }
    }

    typealias Pending = (sessionID: String, id: String, line: String)

    static func confirmedMissing(dataRoot: URL, sessionID: String) -> Bool {
        guard let url = url(dataRoot: dataRoot, sessionID: sessionID) else { return false }
        var entry = stat()
        guard unsafe lstat(url.path, &entry) == -1 else { return false }
        return errno == ENOENT
    }

    public static func pending(dataRoot: URL, sessionID: String) throws -> (id: String, line: String)? {
        guard let url = url(dataRoot: dataRoot, sessionID: sessionID), let revision = try load(url), revision.deliveredAt == nil else { return nil }
        let name = try MemoryRecallQueryExpansion.names(storeDirectory: dataRoot.appendingPathComponent("memory", isDirectory: true)).user
            ?? "the user"
        return (revision.id, line(revision, name: name))
    }

    public static func markDelivered(dataRoot: URL, sessionID: String, id: String) throws {
        guard let url = url(dataRoot: dataRoot, sessionID: sessionID) else { return }
        let marked = try CredentialFileLock.withLock(url) {
            guard var revision = try load(url), revision.deliveredAt == nil, revision.id == id else { return false }
            revision.deliveredAt = Date()
            try save(revision, to: url)
            return true
        }
        if marked {
            RepairOwed.settle(dataRoot, operation: readOperation, evidence: .init(source: "mind/eye", id: sessionID))
        }
    }

    private static func load(_ url: URL) throws -> Revision? {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Revision.self, from: data)
    }

    static func excerpts(_ hers: String, _ theirs: String, limit: Int = 1_500) -> (hers: String, theirs: String) {
        let a = Array(hers.trimmingCharacters(in: .whitespacesAndNewlines)), b = Array(theirs.trimmingCharacters(in: .whitespacesAndNewlines))
        var head = 0
        while head < min(a.count, b.count), a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < min(a.count, b.count) - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        func cut(_ chars: [Character]) -> String {
            guard chars.count > limit else { return String(chars) }
            let changed = chars.count - head - tail
            let context = max(0, (limit - changed) / 2)
            let start = max(0, head - context), end = min(chars.count, max(start + limit, chars.count - tail + context))
            let window = chars[start..<min(end, start + limit)]
            return (start > 0 ? "…" : "") + String(window) + (start + window.count < chars.count ? "…" : "")
        }
        return (cut(a), cut(b))
    }

    static func line(_ revision: Revision, name: String) -> String {
        let shown = excerpts(revision.hers, revision.theirs)
        func quoted(_ text: String) -> String { "«" + text + "»" }
        let opening = name.prefix(1).uppercased() + name.dropFirst()
        return """
            \(opening) just revised words of mine. I wrote: \(quoted(shown.hers)) They made it: \(quoted(shown.theirs)) \
            If the change only corrects a fact (a date, a name, a number, what happened), it is a correction, not their eye: I take the fact \
            and hold no readings. If it is too slight or too particular to say anything about how they like words, I let it be. Otherwise \
            that choice is their eye, and I can't yet say what the difference means to them. If an open reading of mine about how \(name) \
            likes words written (memory.recall "how \(name) likes my words") predicted this choice where another did not, it settles: I keep \
            the winner as their way (memory.commit, kind preference, provenance noticed, tags ["eye"], supersedes the open one). Otherwise \
            I keep this as an open question: one memory (memory.commit, kind preference, provenance inferred, tags ["eye", "open"]) with \
            both versions and two or three readings of the difference that would write my next draft differently. Until it settles, where \
            my writing for \(name) would come out differently under those readings, I write it one way and offer the other, and their \
            choice settles it.
            """
    }
}
