import Foundation
import PersistenceCore
import NativeAgentShared
import NativeAgentCore
import SenseCore
// Blueprint: | `ChatUpdateNote.swift` | On a version change, one note for the agent with the latest release first and the full notes in reach |

public struct ChatUpdateNoteRecord: Codable, Equatable, Sendable {
    public var from: String
    public var to: String
    public var createdAt: String
    public var note: String
    public var deliveredAt: String?

    public init(from: String, to: String, createdAt: String, note: String, deliveredAt: String? = nil) {
        self.from = from
        self.to = to
        self.createdAt = createdAt
        self.note = note
        self.deliveredAt = deliveredAt
    }
}

public enum ChatUpdateNote {
    public static let retentionSeconds: TimeInterval = 7 * 24 * 60 * 60

    public static func recordURL(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("context", isDirectory: true)
            .appendingPathComponent("update_note.json")
    }

    private static func saved(_ dataRoot: URL) -> Kept<ChatUpdateNoteRecord?> {
        .at(recordURL(dataRoot: dataRoot), empty: nil, form: .json([.sortedKeys]))
    }

    public static func pendingNote(dataRoot: URL, now: Date = Date()) throws -> String? {
        guard let record = try saved(dataRoot).read(.startOver) else { return nil }
        guard record.deliveredAt == nil else { return nil }
        let note = record.note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return nil }
        guard let created = NativeTimestampFormat.parsePlainISO8601(record.createdAt),
              now.timeIntervalSince(created) <= retentionSeconds else { return nil }
        return note
    }

    public static func markDelivered(dataRoot: URL, now: Date = Date(), expectedNote: String? = nil) throws {
        try saved(dataRoot).edit(.startOver) { record in
            guard let undelivered = record, undelivered.deliveredAt == nil else { return }
            if let expectedNote, undelivered.note.trimmingCharacters(in: .whitespacesAndNewlines) != expectedNote { return }
            record?.deliveredAt = NativeTimestampFormat.plainZulu(now)
        }
    }

    public static func write(_ record: ChatUpdateNoteRecord, dataRoot: URL) throws {
        try saved(dataRoot).edit(.startOver) { $0 = record }
    }
}

public enum ChatUpdateNoteDecision: Equatable, Sendable {
    case freshInstall(version: String)
    case unchanged(version: String)
    case updated(from: String, to: String)
    case unavailable(reason: String)
}

extension ChatUpdateNote {
    public static let lastLaunchedVersionDefaultsKey = "NativeAgentLastLaunchedVersion"

    public static let maximumNoteCharacters = 3200

    public static let bundledNotesRelativeDirectory = "docs/release-notes"

    public static func decide(storedVersion: String?, currentVersion: String) -> ChatUpdateNoteDecision {
        let current = currentVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return .unavailable(reason: "The app bundle version is missing or empty.") }
        let stored = storedVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stored, !stored.isEmpty else { return .freshInstall(version: current) }
        guard stored != current else { return .unchanged(version: current) }
        return .updated(from: stored, to: current)
    }

    public static func versionIsLessThan(_ lhs: String, _ rhs: String) -> Bool {
        let a = components(lhs)
        let b = components(rhs)
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0
            let right = index < b.count ? b[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    private static func components(_ version: String) -> [Int] {
        version
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: true)
            .map { part in
                Int(part.prefix(while: { $0.isNumber })) ?? 0
            }
    }

    public static func versionsToReport(
        from stored: String,
        to current: String,
        available: [String]
    ) -> [String] {
        let sorted = available
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted(by: versionIsLessThan)
        let window = sorted.filter { candidate in
            versionIsLessThan(stored, candidate)
                && !versionIsLessThan(current, candidate)
        }
        if window.isEmpty, sorted.contains(current) { return [current] }
        return window
    }

    public static func compose(
        from: String,
        to: String,
        notes: [(version: String, body: String)],
        maximumCharacters: Int = ChatUpdateNote.maximumNoteCharacters
    ) -> String {
        guard notes.contains(where: { !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return "NativeAgent version changed: \(from) → \(to). No change summary is available."
        }
        var text = "NativeAgent updated from \(from) to \(to). What changed:\n"
        for note in notes.reversed() {
            let body = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
            text += "\n— \(note.version) —\n"
            text += body.isEmpty ? "(no notes for this version)\n" : body + "\n"
        }
        if text.count > maximumCharacters { text = String(text.prefix(maximumCharacters)) + "…\n" }
        text += "\nSummarize when asked or when it fits. Don’t announce unprompted. Full notes: files.read \(bundledNotesRelativeDirectory)/<version>.md."
        return text
    }

    @discardableResult
    public static func recordLaunch(
        dataRoot: URL,
        currentVersion: String,
        defaults: UserDefaults,
        now: Date = Date(),
        availableVersions: () throws -> [String],
        noteBody: (String) throws -> String
    ) throws -> ChatUpdateNoteDecision {
        let stored = defaults.string(forKey: ChatUpdateNote.lastLaunchedVersionDefaultsKey)
        let decision = ChatUpdateNote.decide(storedVersion: stored, currentVersion: currentVersion)
        if case .unavailable(let reason) = decision {
            throw ToolFailureError(reason, effects: .none, owner: "app bundle version", recovery: .repair)
        }
        guard case .updated(let from, let to) = decision else {
            defaults.set(currentVersion, forKey: ChatUpdateNote.lastLaunchedVersionDefaultsKey)
            return decision
        }
        let versions = ChatUpdateNote.versionsToReport(
            from: from,
            to: to,
            available: try availableVersions()
        )
        let notes: [(version: String, body: String)] = try versions.map { (version: $0, body: try noteBody($0)) }
        let text = ChatUpdateNote.compose(from: from, to: to, notes: notes)
        let record = ChatUpdateNoteRecord(
            from: from,
            to: to,
            createdAt: NativeTimestampFormat.plainZulu(now),
            note: text
        )
        try ChatUpdateNote.write(record, dataRoot: dataRoot)
        defaults.set(currentVersion, forKey: ChatUpdateNote.lastLaunchedVersionDefaultsKey)
        return decision
    }
}

extension ChatUpdateNote {
    public static func bundledVersions(resources: URL?) throws -> [String] {
        let dir = try bundledNotesDirectory(resources: resources)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        return names
            .filter { $0.hasSuffix(".md") }
            .map { String($0.dropLast(3)) }
            .filter { !$0.isEmpty }
    }

    public static func bundledNote(version: String, resources: URL?) throws -> String {
        guard !version.contains("/"), version != ".", version != ".." else { throw CocoaError(.fileReadInvalidFileName) }
        let dir = try bundledNotesDirectory(resources: resources)
        let url = dir.appendingPathComponent("\(version).md")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func bundledNotesDirectory(resources: URL?) throws -> URL {
        guard let resources else { throw CocoaError(.fileReadNoSuchFile) }
        return resources.appendingPathComponent(bundledNotesRelativeDirectory, isDirectory: true)
    }

    @discardableResult
    public static func recordLaunchAtStartup(
        dataRoot: URL,
        currentVersion: String,
        resources: URL?,
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) -> ChatUpdateNoteDecision {
        do {
        let decision = try recordLaunch(
            dataRoot: dataRoot,
            currentVersion: currentVersion.trimmingCharacters(in: .whitespacesAndNewlines),
            defaults: defaults,
            now: now,
            availableVersions: { try bundledVersions(resources: resources) },
            noteBody: { try bundledNote(version: $0, resources: resources) }
        )
        return decision
        } catch {
            let words = """
                The update note could not be prepared: \(error.localizedDescription). The launch version was not advanced. \
                The next launch prepares it again.
                """
            nativeLog("[update-note] %@", words)
            return .unavailable(reason: words)
        }
    }
}
