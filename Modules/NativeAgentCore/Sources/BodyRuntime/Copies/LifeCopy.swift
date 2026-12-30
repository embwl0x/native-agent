import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `LifeCopy.swift` | A copy of the whole life at one moment: its manifest, the receipt beside it, what a person can read about it, and the earlier forms it still loads from |

struct CopyRow: Codable, Equatable, Sendable {
    let path: String
    let sizeBytes: Int64
    let sha256: String
    var pack: String?
    var stamp: String?
    var mode: Int?
    var selections: [String]?
}

struct CopyLink: Codable, Equatable, Sendable {
    let path: String
    let target: String
}

public struct WithheldFile: Codable, Equatable, Sendable {
    public let path: String
    public let reason: String
}

struct CopyManifest: Codable, Sendable {
    static let filename = "manifest.json"
    static let byteLimit = 512 * 1024 * 1024

    var app = "NativeAgent"
    let id: String
    let kind: String
    let createdAt: String
    var integrityVersion: Int? = 2
    var scopeVersion: Int? = 5
    let reason: String?
    let copied: [String]
    let files: [CopyRow]
    let links: [CopyLink]?
    let lifeID: String?
    let personaRoot: String?
    var dataRoot: String?
    var agent: String?
    var mac: String?
    let version: String?
    var withheld: [WithheldFile]?
    var ancestry: CopyHistory?

    static func decode(_ bytes: Data) throws -> CopyManifest {
        let manifest = try JSONDecoder().decode(CopyManifest.self, from: bytes)
        guard manifest.app == "NativeAgent", ["offdisk_backup", "backup"].contains(manifest.kind) else {
            throw CopyFiles.error(422, "This is not a copy NativeAgent made.")
        }
        var seen: Set<String> = []
        var total: Int64 = 0
        for file in manifest.files {
            guard CopyFiles.isValidPath(file.path), CopyFiles.isValidSHA256(file.sha256), file.sizeBytes >= 0, file.sizeBytes <= Int64.max - total,
                  file.pack.map(CopyPlace.isCopyFolderName) != false, seen.insert(file.path).inserted else {
                throw CopyFiles.error(422, "The copy's list of files is damaged at \(file.path.prefix(200)).")
            }
            total += file.sizeBytes
        }
        var links: Set<String> = []
        for link in manifest.links ?? [] {
            guard CopyFiles.isValidPath(link.path), !link.target.isEmpty, link.target.utf8.count <= 4_096,
                  !seen.contains(link.path), links.insert(link.path.lowercased()).inserted else {
                throw CopyFiles.error(422, "The copy's list of links is damaged at \(link.path.prefix(200)).")
            }
            guard !CopyLaw.leadsToStore(link.path) else {
                throw CopyFiles.error(422, "The copy holds a link where what I keep belongs, at \(link.path.prefix(200)).")
            }
        }
        for link in links {
            var parent = (link as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                guard !links.contains(parent) else {
                    throw CopyFiles.error(422, "The copy's list of links overlaps itself at \(link.prefix(200)).")
                }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        return manifest
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

public struct CopySummary: Codable, Equatable, Sendable {
    public var agent: String?
    public var mac: String?
    public var version: String?
    public var conversations: Int
    public var memories: Int?
    public var made: Int
    public var files: Int
    public var bytes: Int64
    public var withheld: Int
    public var withheldNames: [WithheldFile]

    var emptyHistory: Bool { conversations == 0 && memories == 0 }

    init(manifest: CopyManifest, memories: Int? = nil) {
        agent = manifest.agent
        mac = manifest.mac
        version = manifest.version
        self.memories = memories
        conversations = Set(manifest.files.compactMap { $0.sizeBytes > 0 ? CopySummary.conversation(in: $0.path) : nil }).count
        made = Set(manifest.files.lazy.filter { $0.path.hasPrefix("make/") }
            .compactMap { $0.path.split(separator: "/").dropFirst().first }).count
        files = manifest.files.count
        bytes = manifest.files.reduce(0) { $0 + $1.sizeBytes }
        let left = manifest.withheld ?? []
        withheld = left.count
        var room = 24_000
        withheldNames = Array(left.prefix(while: { row in
            room -= row.path.utf8.count + row.reason.utf8.count + 32
            return room > 0
        }))
    }

    static func conversation(in path: String) -> String? {
        for folder in ["chat/messages/", "chat/archive/messages/"] where path.hasPrefix(folder) && path.hasSuffix(".jsonl") {
            return String(path.dropFirst(folder.count).dropLast(".jsonl".count))
        }
        return nil
    }
}

struct CopyReceipt: Codable, Equatable, Sendable {
    static let filename = "completion.json"
    static let archiveName = "snapshot.aar"
    static let byteLimit = 65_536

    let snapshot: String
    let capturedAt: String
    let manifestSHA256: String
    let identitySHA256: String
    let archiveSHA256: String
    let sizeBytes: Int64
    let packs: [String]?
    let daily: Bool?
    var summary: CopySummary?
    var ancestry: CopyHistory?

    var isByItself: Bool { daily ?? true }
}

public struct LifeCopy: Identifiable, Equatable, Sendable {
    public enum Form: Equatable, Sendable { case packed, folder, point, earlier }

    public internal(set) var id: String
    public let at: Date
    public let form: Form
    let place: CopyPlace
    let url: URL
    var receipt: CopyReceipt?
    public var summary: CopySummary?
    var covers: [String]?
    var trouble: String?
    var lifeID: String?
    var earlierHistory: CopyHistory?
    var ancestry: CopyHistory? { receipt?.ancestry ?? earlierHistory }

    var parts: [String] { [url.lastPathComponent] + (receipt?.packs ?? []) }

    var recordAway: Bool { form == .packed && receipt == nil && trouble == nil }
}
