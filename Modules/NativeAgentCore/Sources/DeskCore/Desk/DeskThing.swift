import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `DeskThing.swift` | One thing an act was about: its path or place, the exact revision that stood there or that nothing does, whether the act changed it and whether the words of the work name it; the one reading of a file, a folder and a piece in Make as such a thing, another agent's session and a web page as they stood when they were read, whether one still stands as it did, whether it is scratch in the Mac's temporary folders, and when a look at one shows what stands: the exact revision, or for what is gone its name or the listing of its folder |

package struct DeskSight: Sendable {
    package let words: String?
    package let read: DeskThing?

    package init(_ words: String?, read: DeskThing? = nil) {
        self.words = words
        self.read = read
    }
}

public struct DeskThing: Sendable, Hashable {
    package let name: String
    package let revision: Int64?
    package let changed: Bool
    package let absent: Bool
    package var promised = false
    package var readAct: String?

    package init(_ name: String, revision: Int64? = nil, changed: Bool = false, absent: Bool = false) {
        self.name = name
        self.revision = revision
        self.changed = changed
        self.absent = absent
    }

    package init?(_ value: JSONValue) {
        guard let row = value.objectValue, let name = row["thing"]?.nonblankString else { return nil }
        self.name = name
        if case .int(let revision)? = row["revision"] { self.revision = revision } else { revision = nil }
        changed = row["changed"] == .bool(true)
        absent = row["absent"] == .bool(true)
        readAct = row["readAct"]?.nonblankString
        promised = row["promised"] == .bool(true)
    }

    package static func file(_ url: URL, changedSince started: Date? = nil) -> DeskThing? {
        guard let facts = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
              facts.isRegularFile == true, let written = facts.contentModificationDate else { return nil }
        return DeskThing(url.path, revision: stamp(written), changed: started.map { written >= $0.addingTimeInterval(-0.05) } ?? false)
    }

    package static func folder(_ url: URL) -> DeskThing? {
        guard let facts = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
              facts.isDirectory == true, let written = facts.contentModificationDate else { return nil }
        return DeskThing(url.standardizedFileURL.path, revision: stamp(written))
    }

    package static func standing(_ name: String, in dataRoot: URL) throws -> DeskThing {
        if let ref = madeRef(name) {
            guard let newest = try MakeStudio(dataRoot: dataRoot).readMeta(ref)?.versions.last else { return DeskThing(name, absent: true) }
            return .made(ref, version: newest.n)
        }
        guard name.hasPrefix("/") else { return DeskThing(name) }
        let url = URL(fileURLWithPath: name)
        if let thing = Self.file(url) ?? Self.folder(url) { return thing }
        return try missing(name) ?? DeskThing(name)
    }

    package static func missing(_ name: String) throws -> DeskThing? {
        let url = URL(fileURLWithPath: name)
        guard try VerifiedPath.entryMetadata(url) == nil else { return nil }
        return DeskThing(name, revision: folder(url.deletingLastPathComponent())?.revision, absent: true)
    }

    package func stands(in dataRoot: URL) throws -> Bool {
        let now = try Self.standing(name, in: dataRoot)
        return absent ? now.absent : !now.absent && now.revision == revision
    }

    private static func stamp(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1_000) }
    package var moment: Date? { revision.map { Date(timeIntervalSince1970: Double($0) / 1_000) } }

    private static let sessionPlace = "session:"
    package static func session(_ id: String, read at: Date) -> DeskThing { DeskThing(sessionPlace + id, revision: stamp(at)) }
    package var session: String? { name.hasPrefix(Self.sessionPlace) ? String(name.dropFirst(Self.sessionPlace.count)) : nil }
    package func holds(_ stopped: Date) -> Bool { revision.map { Self.stamp(stopped) <= $0 } ?? false }

    package static func webPage(_ address: String, read at: Date) -> DeskThing { DeskThing(address, revision: stamp(at)) }
    package var isWebPage: Bool { name.hasPrefix("http://") || name.hasPrefix("https://") }

    package static func made(_ ref: String, version: Int?, changed: Bool = false) -> DeskThing {
        DeskThing(PageAddress.make + ref, revision: version.map(Int64.init), changed: changed)
    }
    package static func madeRef(_ name: String) -> String? {
        let ref = PageAddress.id(name, kind: "piece")
        return ref == name ? nil : ref
    }
    package var checkSubject: DeskThing {
        DeskThing(name, revision: Self.madeRef(name) == nil ? nil : revision)
    }
    package var isScratch: Bool { Self.isScratch(name) }
    package static func isScratch(_ path: String) -> Bool {
        ["/private/tmp/", "/private/var/folders/", "/tmp/", "/var/folders/"].contains { path.hasPrefix($0) }
    }
    package static func isPlace(_ name: String) -> Bool { name.hasPrefix("/") || name.hasPrefix("page:") }

    package var json: JSONValue {
        var row: [String: JSONValue] = ["thing": .string(name)]
        row["revision"] = revision.map(JSONValue.int)
        if changed { row["changed"] = .bool(true) }
        if absent { row["absent"] = .bool(true) }
        if let readAct { row["readAct"] = .string(readAct) }
        if promised { row["promised"] = .bool(true) }
        return .object(row)
    }

    private var isVersioned: Bool { name.hasPrefix("/") || Self.madeRef(name) != nil }
    private func lists(_ gone: DeskThing) -> Bool {
        !absent && gone.absent && gone.name.hasPrefix("/") && name == (gone.name as NSString).deletingLastPathComponent
    }

    package func covers(_ made: DeskThing) -> Bool {
        if lists(made) { return true }
        guard name == made.name, absent == made.absent else { return false }
        guard let since = made.revision, let revision else { return made.revision == nil || !isVersioned }
        return revision >= since
    }

    package func shows(_ standing: DeskThing) -> Bool {
        if lists(standing) { return revision == standing.revision }
        guard name == standing.name, absent == standing.absent else { return false }
        if absent { return revision == nil || revision == standing.revision }
        if standing.revision == nil { return !isVersioned }
        return revision == standing.revision
    }
}
