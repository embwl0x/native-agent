import Foundation
import NativeAgentShared
// Blueprint: | `ConversationFiles.swift` | A message's file brought from iCloud: held to the size and hash its record names before anyone sees it, kept under that hash for its pairing, and laid where it was asked for only while the phone still belongs to that pairing |

struct ConversationFile: Sendable, Hashable {
    enum Source: Sendable, Hashable {
        case current
        case captured(ConversationFile?)
    }

    let record: String
    let said: ZoneMessage.File

    init?(_ id: String, in files: [ZoneMessage.File], record: String) {
        guard !id.isEmpty, let index = files.firstIndex(where: { $0.attachment == id }) else { return nil }
        self.record = ZoneName.file(index, of: record)
        said = files[index]
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(record)
        hasher.combine(said.sha256)
    }

    var digest: String? {
        let hash = said.sha256
        return hash.count == 64 && hash.allSatisfy(\.isHexDigit) ? hash : nil
    }

    func verifies(_ url: URL, invalidating entry: URL) -> Bool {
        do {
            try check(url)
            return true
        } catch {
            try? FileManager.default.removeItem(at: entry)
            return false
        }
    }

    func check(_ url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard said.bytes <= 0 || data.count == said.bytes, digest.map({ SHA256Hex.of(data) == $0.lowercased() }) ?? true else {
            throw SyncError.persistence("I couldn’t verify this copy against the file that was sent.")
        }
    }
}

enum ConversationFiles {
    private static var root: URL { URL.cachesDirectory.appending(path: "Conversation", directoryHint: .isDirectory) }

    static func cached(_ file: ConversationFile, in zone: String) -> URL? {
        file.digest.map { root.appending(path: zone).appending(path: $0) }
    }

    @concurrent
    static func bring(_ file: ConversationFile, from held: PhoneHand.Hold, to place: URL,
                      progress: (@Sendable (Double) -> Void)?) async throws -> String {
        let files = FileManager.default, kept = cached(file, in: held.zone)
        let arrived = files.temporaryDirectory.appending(path: "file-" + UUID().uuidString)
        defer { try? files.removeItem(at: arrived) }
        var whole = arrived
        if let kept, files.fileExists(atPath: kept.path), file.verifies(kept, invalidating: kept) {
            whole = kept
        } else {
            let (current, transport) = try await PhoneHand.shared.road()
            guard current.zone == held.zone else { throw CancellationError() }
            try await transport.fetchZoneFile(file.record, in: held.zone, to: arrived, progress: progress)
            try file.check(arrived)
            if let kept {
                try files.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? files.moveItem(at: arrived, to: kept)) != nil { whole = kept }
            }
        }
        guard await PhoneHand.shared.isCurrent(held) else { throw CancellationError() }
        let folder = place.deletingLastPathComponent(), part = folder.appending(path: UUID().uuidString + ".part")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.copyItem(at: whole, to: part)
        try? files.removeItem(at: place)
        try files.moveItem(at: part, to: place)
        return try file.digest?.lowercased() ?? SHA256Hex.of(Data(contentsOf: place, options: .mappedIfSafe))
    }

    static func forget(allBut zone: String) {
        for folder in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where folder.lastPathComponent != zone { try? FileManager.default.removeItem(at: folder) }
    }
}
