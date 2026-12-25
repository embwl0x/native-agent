import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MakeStudio+Takes.swift` | The tries of a piece: what the agent made and opened to look at, kept under the piece's own numbers with the files it was made by, off the shelf until it is shown, sent or chosen, which makes it a version; one gathered into another piece still answers to the address it was given; it joins the piece made before at its path, or the one piece made by a file that was changed since, and otherwise stands by itself, unshown; the version a piece stands at, and what `piece:<ref>` and `piece:<ref>@<n>` name |

extension MakeStudio {
    static let unshown = "unshown"

    package func take(_ file: URL, by sources: [URL], for reason: Reason) throws -> (ref: String, n: Int)? {
        guard NativeAgentWorkspaceRoot.relativePath(NativeAgentWorkspaceRoot.canonicalFileURL(file).path,
                                                    under: NativeAgentWorkspaceRoot.canonicalFileURL(root).path) == nil else { return nil }
        return try CredentialFileLock.withLock(root) {
            let before = try lastMade(at: file)
            let coming = binding(file, Coming(sources: sources, origin: file), in: before?.meta)
            if let before, holds(before.meta.ref, before.version, file), matches(coming, before.meta.ref, before.version) { return (before.meta.ref, before.version.n) }
            let kind = Self.kindWord(type: Self.fileType(file))
            var meta = try before.map(\.meta).flatMap { self.kind(of: $0) == kind ? $0 : nil } ?? remade(by: sources, as: kind) ?? unused()
            if meta.all.isEmpty { meta.reason = reason.laid(over: nil) }
            let made = try append(file, meta: &meta, coming: coming, shown: false, keeping: [:])
            return (made.ref, made.version.n)
        }
    }

    package func showing(_ ref: String, version n: Int?) throws -> Meta? {
        let found = try readMeta(ref)
        guard let n, found?.takes?.contains(where: { $0.n == n }) == true else { return found }
        return try CredentialFileLock.withLock(root) {
            guard var meta = try readMeta(ref) else { return nil }
            try stand(n, in: &meta)
            return meta
        }
    }

    func stand(_ n: Int, in meta: inout Meta) throws {
        if let take = meta.takes?.first(where: { $0.n == n }) { try stand(take, in: &meta) }
    }

    package func choose(_ ref: String, _ n: Int?) throws {
        try CredentialFileLock.withLock(root) {
            guard var meta = try readMeta(ref) else { return }
            if let n { try stand(n, in: &meta) }
            guard meta.chosen != n else { return }
            meta.chosen = n
            try write(meta)
        }
    }

    public func standing(_ ref: String) throws -> (version: Version, file: URL)? {
        guard let meta = try readMeta(ref), let version = meta.chosen.flatMap(meta.made) ?? meta.versions.last else { return nil }
        return (version, try checkedFile(ref, version))
    }

    public func pointed(_ address: String) throws -> (version: Version, file: URL)? {
        let parts = address.dropFirst(address.hasPrefix("piece:") ? "piece:".count : 0).split(separator: "@", maxSplits: 1).map(String.init)
        guard let ref = parts.first else { return nil }
        guard parts.count == 2 else { return try standing(ref) }
        if let version = try Int(parts[1]).flatMap({ try readMeta(ref)?.made($0) }) { return (version, try checkedFile(ref, version)) }
        let was = parts.joined(separator: "@")
        for ref in try shelfRefs() ?? [] {
            if let version = (try? readMeta(ref))?.all.first(where: { $0.was == was }) { return (version, try checkedFile(ref, version)) }
        }
        return nil
    }

    func stand(_ file: URL, in meta: inout Meta, prompt: String?, model: String?, making: Making?, coming: Coming, reason: Reason?) throws -> Version? {
        guard let place = origin(coming), let from = coming.origin else { return nil }
        if let tried = try lastMade(at: from)?.meta, tried.ref != meta.ref, tried.versions.isEmpty, kind(of: tried) == Self.kindWord(type: Self.fileType(file)) {
            try gather(tried, into: &meta)
        }
        guard var take = meta.takes?.last(where: { $0.origin == place }), take.n > meta.versions.last?.n ?? 0,
              holds(meta.ref, take, file), accepts(coming, meta.ref, take) else { return nil }
        take.evidence = coming.evidence
        (take.prompt, take.model, take.making, take.changed) = (prompt, model, making, coming.changed)
        if take.kept == nil { take.kept = try keep(coming.sources, beside: take.n, of: meta.ref) }
        if let reason { meta.reason = reason.laid(over: meta.reason) }
        try stand(take, in: &meta)
        return take
    }

    private func stand(_ take: Version, in meta: inout Meta) throws {
        let before = meta.versions.last
        let rest = (meta.takes ?? []).filter { $0.n != take.n }
        meta.takes = rest.isEmpty ? nil : rest
        meta.versions = (meta.versions + [take]).sorted { $0.n < $1.n }
        if meta.versions.last == take { try followParts(meta, from: before, to: take) }
        try write(meta)
    }

    private func gather(_ tried: Meta, into meta: inout Meta) throws {
        let takes = tried.takes ?? []
        _ = try meta.nextNumber(adding: takes.count)
        for take in takes {
            var moved = take
            (moved.n, moved.was) = (meta.last + 1, "\(tried.ref)@\(take.n)")
            moved.file = "v\(moved.n)" + take.file.drop { $0 != "." }
            let copy = url(meta.ref, moved), sources = sourcesFolder(tried.ref, take.n), kept = sourcesFolder(meta.ref, moved.n)
            try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
            for left in [copy, kept] where FileManager.default.fileExists(atPath: left.path) { try FileManager.default.removeItem(at: left) }
            try FileManager.default.copyItem(at: url(tried.ref, take), to: copy)
            if take.kept != nil { try FileManager.default.copyItem(at: sources, to: kept) }
            meta.takes = (meta.takes ?? []) + [moved]
        }
        try write(meta)
        do { try FileManager.default.removeItem(at: folder(tried.ref)) }
        catch { nativeLog("Make takes gathered into %@ still stand at %@: %@", meta.ref, tried.ref, error.localizedDescription) }
    }

    private func remade(by sources: [URL], as kind: String) throws -> Meta? {
        guard !sources.isEmpty else { return nil }
        let paths = Dictionary(sources.map { (NativeAgentWorkspaceRoot.canonicalFileURL($0).path, $0) }) { first, _ in first }
        var found: [Meta] = []
        for ref in try shelfRefs() ?? [] where ref != Self.tableRef {
            guard let meta = try? readMeta(ref), self.kind(of: meta) == kind else { continue }
            func isChanged(_ made: Version) -> Bool? {
                let same = (made.kept ?? []).compactMap { kept in
                    paths[NativeAgentWorkspaceRoot.canonicalFileURL(URL(fileURLWithPath: kept.from)).path].map { (file(of: kept, ref, made), $0) }
                }
                return same.isEmpty ? nil : same.contains { !FileManager.default.contentsEqual(atPath: $0.0.path, andPath: $0.1.path) }
            }
            if meta.all.lazy.reversed().compactMap(isChanged).first == true { found.append(meta) }
        }
        let shown = found.filter { !$0.versions.isEmpty }
        return shown.count == 1 ? shown[0] : shown.isEmpty && found.count == 1 ? found[0] : nil
    }

    func unused() throws -> Meta {
        while true {
            let ref = String(UUID().uuidString.lowercased().prefix(8))
            if try readMeta(ref) == nil { return Meta(ref: ref, versions: []) }
        }
    }

    private func kind(of meta: Meta) -> String? {
        (meta.versions.last ?? meta.takes?.last).map { Self.kindWord(type: Self.fileType(url(meta.ref, $0))) }
    }

    func holds(_ ref: String, _ version: Version, _ file: URL) -> Bool {
        FileManager.default.contentsEqual(atPath: url(ref, version).path, andPath: file.path)
    }
}

extension MakeStudio.Meta {
    public var newest: MakeStudio.Version? { versions.last }
    public var all: [MakeStudio.Version] { takes.map { (versions + $0).sorted { $0.n < $1.n } } ?? versions }
    public func made(_ n: Int) -> MakeStudio.Version? { versions.first { $0.n == n } ?? takes?.first { $0.n == n } }
    func nextNumber(adding count: Int = 1) throws -> Int {
        let (next, exhausted) = last.addingReportingOverflow(count)
        guard !exhausted else {
            throw MakeStudio.Refusal(reason: "version_exhausted", message: "Make has no version numbers left for this ref. Nothing was written.")
        }
        return next
    }

    var last: Int { max(versions.last?.n ?? 0, takes?.last?.n ?? 0) }
}
