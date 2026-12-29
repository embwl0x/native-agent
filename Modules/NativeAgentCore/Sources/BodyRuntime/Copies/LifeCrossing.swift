import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `LifeCrossing.swift` | What crosses from this life into the next before they are exchanged: everything a copy never holds, what the user had the agent forget, what the clock already did, and conversation versions no phone has seen |

enum LifeCrossing {
    static func cross(from root: URL, into next: URL, life: NextLife) async throws -> NextLife {
        try removePartialCarry(in: next, life: life)
        try requireStores(in: next)
        var taken = try await CopyHistory.carryLater(into: next, beside: root, life: life, downloading: false)
        let plan = try GoingBack.remaining(taken, root: root, staged: next, checkingLive: false)
        try plan.room.check()
        do {
            taken.carrying = true
            taken.carriedSelections = plan.local.carriedSelections
            try taken.save(in: next)
            let left = try plan.local.write(to: next)
            if !left.isEmpty {
                taken.notes.append("These logs and caches stayed in my earlier life: " + left.prefix(3).joined(separator: ", ")
                    + (left.count > 3 ? " and \(left.count - 3) more." : "."))
            }
            try requireStores(in: next)
            try OldRestore.letGo(in: next)
            try raiseConversations(in: next)
            var ancestry = try life.covers == nil ? life.ancestry : CopyHistory.read(in: root)
            ancestry?.branch = life.id
            try ancestry?.save(in: next)
            try DataRootLife.begin(in: next, id: life.id)
            return taken
        } catch {
            guard DiskRoom.full(error) else { throw error }
            try removePartialCarry(in: next, life: taken)
            throw plan.room.failure(error)
        }
    }

    static func requireStores(in next: URL) throws {
        for store in CopyLaw.stores {
            var place = next
            for part in store.split(separator: "/") {
                place.appendPathComponent(String(part), isDirectory: false)
                guard let info = try CopyFiles.entry(place) else { break }
                guard info.st_mode & S_IFMT != S_IFLNK else {
                    throw CopyFiles.error(422, "\(place.lastPathComponent) is a link where what I keep belongs (\(store)), so I will not write through it.")
                }
            }
        }
    }

    static func removePartialCarry(in next: URL, life: NextLife) throws {
        if life.carrying == true || life.stagedBytes == nil { try clear(next, "", life) }
    }

    private static func children(of folder: URL, _ path: String) throws -> [(url: URL, path: String)] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted().map {
            (folder.appendingPathComponent($0), path.isEmpty ? $0 : path + "/" + $0)
        }
    }

    private static func clear(_ folder: URL, _ path: String, _ life: NextLife) throws {
        for child in try children(of: folder, path) where child.path != NextLife.marker {
            if path == MacChatFiles.held, life.carriedSelections?.contains(child.url.lastPathComponent) == true {
                try FileManager.default.removeItem(at: child.url)
            } else if life.covering(child.path) || life.holdsCovered(child.path) {
                if try CopyFiles.isFolder(child.url) { try clear(child.url, child.path, life) }
            } else {
                try FileManager.default.removeItem(at: child.url)
            }
        }
    }

    private static func acknowledge(_ row: inout [String: JSONValue], in next: URL) {
        guard case .string(let raw)? = row["id"], let id = NativeAgentChatSessionID.normalizedPathComponent(raw),
              let known = row[ChatSessionIndexFile.acknowledgedTranscriptKey]?.objectValue?["bytes"],
              let standing = ChatSessionIndexFile.transcriptVersion(at: DataRootPaths.liveTranscript(id, in: next)),
              standing.objectValue?["bytes"] == known else { return }
        row[ChatSessionIndexFile.acknowledgedTranscriptKey] = standing
    }

    private static func raiseConversations(in next: URL) throws {
        let index = DataRootPaths.chatSessionIndex(in: next)
        let archive = next.appendingPathComponent("chat/archive/sessions.jsonl")
        var rows = try CopyFiles.exists(index) ? ChatSessionIndexFile.loadObjectRowsForMutation(at: index) : []
        let archived: [(line: Data, row: [String: JSONValue]?)] = try CopyFiles.exists(archive)
            ? Data(contentsOf: archive).split(separator: 10).map { line in (line: Data(line), row: (try? JSONValue.parse(Data(line)))?.objectValue) } : []
        let highest = (rows + archived.compactMap(\.row)).compactMap(ChatSessionIndexFile.transcriptGeneration(in:)).max() ?? 0
        let version = max(Int64(Date().timeIntervalSince1970), highest < Int64.max - 1 ? highest + 1 : highest)
        for position in rows.indices {
            rows[position][ChatSessionIndexFile.transcriptGenerationKey] = .int(version)
            acknowledge(&rows[position], in: next)
        }
        if !rows.isEmpty { try ChatSessionIndexFile.write(rows, to: index) }
        guard !archived.isEmpty else { return }
        var bytes = Data()
        for item in archived {
            if var row = item.row {
                row[ChatSessionIndexFile.transcriptGenerationKey] = .int(version)
                bytes.append(try JSONValue.object(row).serializedData(pretty: false))
            } else { bytes.append(item.line) }
            bytes.append(10)
        }
        try DurableFiles.writeDataAtomicDurable(bytes, to: archive)
    }
}
