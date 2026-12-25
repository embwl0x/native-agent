import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MakeStudio+Coming.swift` | What comes with a version: the path it was made at, by which the next file from there finds its piece; the files it was made from, cloned beside it read-only as they were and never rewritten, so the same bytes from other sources are a new version; the pictures a document names kept with them, found again by the name it gives them, and those that are not there named; and the words said of what changed |

extension MakeStudio {
    public struct Coming: Sendable {
        package var evidence: [Evidence]?
        var pictures: [String: String]?
        public var sources: [URL]
        public var changed: String?
        public var origin: URL?
        public init(sources: [URL] = [], changed: String? = nil, origin: URL? = nil) {
            self.sources = sources; self.changed = changed; self.origin = origin
        }
    }

    public struct Kept: Codable, Sendable, Equatable {
        public let name: String
        public let from: String
    }

    func sourcesFolder(_ ref: String, _ n: Int) -> URL {
        folder(ref).appendingPathComponent("sources", isDirectory: true).appendingPathComponent("v\(n)", isDirectory: true)
    }

    public func file(of kept: Kept, _ ref: String, _ version: Version) -> URL { sourcesFolder(ref, version.n).appendingPathComponent(kept.name) }

    func keep(_ sources: [URL], beside n: Int, of ref: String) throws -> [Kept]? {
        guard !sources.isEmpty else { return nil }
        let place = sourcesFolder(ref, n)
        let coming = place.deletingLastPathComponent().appendingPathComponent(".v\(n)-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: coming, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: coming) }
        var kept: [Kept] = [], taken: Set<String> = [], paths: Set<String> = []
        for source in sources where paths.insert(source.path).inserted {
            let given = source.lastPathComponent as NSString
            var name = given as String, again = 2
            while !taken.insert(name.lowercased()).inserted {
                name = given.deletingPathExtension + "-\(again)" + (given.pathExtension.isEmpty ? "" : "." + given.pathExtension)
                again += 1
            }
            let copy = coming.appendingPathComponent(name)
            try FileManager.default.copyItem(at: source, to: copy)
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: copy.path)
            kept.append(Kept(name: name, from: source.path))
        }
        if FileManager.default.fileExists(atPath: place.path) { try FileManager.default.removeItem(at: place) }
        try FileManager.default.moveItem(at: coming, to: place)
        return kept
    }

    package static func beside(_ file: URL, at home: URL?) -> [URL] {
        guard ["md", "markdown"].contains(fileType(file)), let words = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return DocumentPicture.addresses(words).compactMap { place($0, from: home) }
    }

    func binding(_ file: URL, _ original: Coming, in meta: Meta?, editing: Bool = false) -> Coming {
        guard original.pictures == nil, ["md", "markdown"].contains(Self.fileType(file)),
              let text = try? String(contentsOf: file, encoding: .utf8) else { return original }
        var coming = original
        var pictures: [String: String] = [:]
        for address in DocumentPicture.addresses(text) where !address.hasPrefix("data:") {
            let source: URL?
            if editing, let meta, let previous = meta.versions.last, let kept = picture(address, in: meta, previous) {
                source = kept
            } else if address.hasPrefix("piece:") {
                source = try? pointed(address)?.file
            } else if let place = Self.place(address, from: original.origin) {
                let path = NativeAgentWorkspaceRoot.canonicalFileURL(place).path
                source = original.sources.first { NativeAgentWorkspaceRoot.canonicalFileURL($0).path == path }
            } else if let meta, let previous = meta.versions.last {
                source = picture(address, in: meta, previous)
            } else { source = nil }
            guard let source, (try? source.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            pictures[address] = source.path
            coming.sources.append(source)
        }
        coming.pictures = pictures
        return coming
    }

    func matches(_ coming: Coming, _ ref: String, _ version: Version) -> Bool {
        guard version.pictures == coming.pictures else { return false }
        return coming.sources.allSatisfy { source in
            version.kept?.contains { ($0.from == source.path || !FileManager.default.fileExists(atPath: $0.from))
                && FileManager.default.contentsEqual(atPath: file(of: $0, ref, version).path, andPath: source.path) } == true
        }
    }

    @concurrent package func picturesMissing(_ ref: String, _ version: Version) async -> [String] {
        let file = url(ref, version)
        if Self.fileType(file) == Reel.type, let reel = try? Reel(String(contentsOf: file, encoding: .utf8)) {
            let stand = takes(reel)
            return reel.takes.map(\.address).filter { stand[$0] == nil }
        }
        guard ["md", "markdown"].contains(Self.fileType(file)), let meta = try? readMeta(ref),
              let words = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        var missing: [String] = []
        for (index, address) in DocumentPicture.addresses(words).enumerated() {
            if (try? await DocumentPicture.read(address) { picture($0, in: meta, version) }) != nil { continue }
            missing.append(DocumentPicture.omission(address, index: index, unbound: version.pictures == nil))
        }
        return missing
    }

    private static func place(_ address: String, from home: URL?) -> URL? {
        if let url = URL(string: address), let scheme = url.scheme, scheme.count > 1 { return url.isFileURL ? url : nil }
        return address.hasPrefix("/") ? URL(fileURLWithPath: address) : home?.deletingLastPathComponent().appendingPathComponent(address)
    }

    func picture(_ address: String, in meta: Meta, _ version: Version) -> URL? {
        if let pictures = version.pictures {
            guard let path = pictures[address], let kept = version.kept?.first(where: { $0.from == path }) else { return nil }
            return file(of: kept, meta.ref, version)
        }
        if address.hasPrefix("piece:") {
            guard address.contains("@") else { return nil }
            return try? pointed(address)?.file
        }
        for made in meta.versions.reversed() where made.n <= version.n {
            guard let place = Self.place(address, from: made.origin.map { URL(fileURLWithPath: $0) }) else { continue }
            let path = NativeAgentWorkspaceRoot.canonicalFileURL(place).path
            if let kept = made.kept?.first(where: { NativeAgentWorkspaceRoot.canonicalFileURL(URL(fileURLWithPath: $0.from)).path == path }) {
                return file(of: kept, meta.ref, made)
            }
        }
        return nil
    }

    func origin(_ coming: Coming) -> String? {
        coming.origin.map { NativeAgentWorkspaceRoot.canonicalFileURL($0).path }.flatMap {
            NativeAgentWorkspaceRoot.relativePath($0, under: NativeAgentWorkspaceRoot.canonicalFileURL(root).path) == nil ? $0 : nil
        }
    }

    func accepts(_ coming: Coming, _ ref: String, _ version: Version) -> Bool {
        matches(coming, ref, version) || (version.kept == nil && version.pictures == nil && coming.pictures == nil)
    }

    func lay(_ coming: Coming, on n: Int, of meta: inout Meta) throws -> Version? {
        guard let at = meta.versions.firstIndex(where: { $0.n == n }) else { return nil }
        guard meta.ref != Self.tableRef || (coming.sources.isEmpty && coming.changed == nil) else { throw Refusal.tableDoor }
        let standing = meta.versions[at], stood = meta
        if let evidence = coming.evidence, evidence != standing.evidence { return nil }
        guard accepts(coming, meta.ref, standing) else { return nil }
        if meta.versions[at].origin == nil { meta.versions[at].origin = origin(coming) }
        if let changed = coming.changed { meta.versions[at].changed = changed }
        if standing.kept == nil { meta.versions[at].kept = try keep(coming.sources, beside: n, of: meta.ref) }
        if meta != stood { try write(meta) }
        return meta.versions[at]
    }

    func lastMade(at origin: URL) throws -> (meta: Meta, version: Version)? {
        let path = NativeAgentWorkspaceRoot.canonicalFileURL(origin).path
        var found: (meta: Meta, version: Version)?
        for ref in try shelfRefs() ?? [] where ref != Self.tableRef {
            guard let meta = try? readMeta(ref), let version = meta.all.last(where: { $0.origin == path }),
                  found.map({ $0.version.created < version.created }) ?? true else { continue }
            found = (meta, version)
        }
        return found
    }

    package func next(after file: URL, type: String) throws -> String? {
        guard let made = try lastMade(at: file), let newest = made.meta.versions.last ?? made.meta.takes?.last,
              Self.kindWord(type: Self.fileType(url(made.meta.ref, newest))) == Self.kindWord(type: type) else { return nil }
        return made.meta.ref
    }
}
