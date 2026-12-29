import Foundation
import SenseCore
// Blueprint: | `ContactTranscriptRead.swift` | One contact refresh shares ordered transcript files by owner and successful fetched-run reads, including sessions with no fetches |

final class ContactTranscriptRead {
    let root: URL
    let doors: [String: String]
    private let prefix: String
    private(set) var runs: [String: Set<String>] = [:]
    private lazy var recent = Result { try self.inventory(archives: false) }
    private lazy var complete = Result { try self.inventory(archives: true) }

    init(_ root: URL, doors: [String: String] = [:], prefix: String = ChatSessionRetention.contactPrefix) {
        self.root = root
        self.doors = doors
        self.prefix = prefix
    }

    struct Entry {
        let file: (String, URL)
        let order: Int
        let hot: Bool
    }

    private func inventory(archives: Bool) throws -> [String: [Entry]] {
        let files = try ChatSessionRetention.transcriptFiles(dataRoot: root, prefix: prefix,
            archived: archives ? ChatSessionRetention.archivedTranscripts(dataRoot: root) : [:])
        let hot = root.appendingPathComponent("chat/messages", isDirectory: true).standardizedFileURL.path + "/"
        var groups: [String: [Entry]] = [:]
        for (order, file) in files.enumerated() {
            guard let end = file.0.dropFirst(ChatSessionRetention.contactPrefix.count).firstIndex(of: "-") else { continue }
            let entry = Entry(file: file, order: order, hot: file.1.standardizedFileURL.path.hasPrefix(hot))
            groups[String(file.0[...end]), default: []].append(entry)
        }
        return groups
    }

    func entries(_ owners: [String], archives: Bool) throws -> [Entry] {
        let groups = try (archives ? complete : recent).get()
        if owners.count == 1 { return groups[ContactThread.prefix(owner: owners[0])] ?? [] }
        let keys = Set(owners.map(ContactThread.prefix(owner:)))
        return keys.flatMap { groups[$0] ?? [] }.sorted { $0.order < $1.order }
    }

    func cover(_ files: [(String, URL)]) throws {
        var missing = Set<String>()
        for (session, _) in files where runs[session] == nil { missing.insert(session) }
        guard !missing.isEmpty else { return }
        let found = try ContactReplyReads.finalRuns(root, sessions: missing)
        for session in missing { runs[session] = found[session] ?? [] }
    }

    func fetched(_ files: [(String, URL)]) throws -> [String: Set<String>] {
        try cover(files)
        return files.reduce(into: [:]) { result, file in
            if let fetched = runs[file.0], !fetched.isEmpty { result[file.0] = fetched }
        }
    }
}
