import Foundation
import NativeAgentShared
import Observation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MakeStudio.swift` | Artifact revisions, the takes among them under the same numbers, edit and dismissal settlement, and a shelf that separates unread items from an unread folder; an edit the user made by hand is written with its own id, and adding that id again returns the version it made |

public struct MakeStudio: Sendable {
    public static let tableRef = BoardDocument.tableRef
    public struct Version: Codable, Sendable, Equatable {
        public internal(set) var n: Int
        public internal(set) var file: String
        public let filename: String?
        public internal(set) var prompt: String?
        public internal(set) var model: String?
        public let created: String
        public var madeBy: String?
        public var jobID: String?
        public var peerID: String?
        public var personEditOf: Int?
        public var personEdit: UUID?
        public var making: Making?
        public var hand: String?
        public var origin: String?
        var was: String?
        public var changed: String?
        public var kept: [Kept]?
        package var evidence: [Evidence]?
        var pictures: [String: String]?
    }

    public struct PersonEdit: Sendable, Equatable {
        public let of: Int
        public let id: UUID
        public init(of: Int, id: UUID) { self.of = of; self.id = id }
    }

    public struct Meta: Codable, Sendable, Equatable {
        public internal(set) var ref: String
        public var versions: [Version]
        public var reason: Reason?
        var byHand: Int?
        public internal(set) var takes: [Version]?
        public internal(set) var chosen: Int?
        public internal(set) var said: [Said]?

        var lastByHand: Int? { byHand ?? versions.last { $0.personEditOf != nil }?.n }
    }

    public struct Refusal: Error, LocalizedError, Sendable {
        public let reason: String
        public let message: String
        public var newest: Int?
        public var errorDescription: String? { message }

        public init(reason: String, message: String, newest: Int? = nil) {
            self.reason = reason; self.message = message; self.newest = newest
        }

        static let tableDoor = Refusal(reason: "table_actions_required",
                                       message: "The table changes only through piece.put, piece.cross or piece.remove. Nothing was written.")
    }

    public typealias Chosen = [String: Set<Int>]

    public enum Basis: Sendable, Equatable {
        case anew
        case unread
        case version(Int)
    }

    public let dataRoot: URL
    public var root: URL { dataRoot.appendingPathComponent("make", isDirectory: true) }

    public init(dataRoot: URL) { self.dataRoot = dataRoot }

    public func folder(_ ref: String) -> URL { root.appendingPathComponent(ref, isDirectory: true) }

    private func metadataWatchKey(_ ref: String) -> URL {
        folder(ref).appendingPathComponent("meta.json").standardizedFileURL
    }

    public func url(_ ref: String, _ version: Version) -> URL { folder(ref).appendingPathComponent(version.file) }

    package func piece(at file: URL) throws -> (ref: String, version: Version)? {
        try version(at: file).map { (NativeAgentWorkspaceRoot.canonicalFileURL(file).deletingLastPathComponent().lastPathComponent.lowercased(), $0) }
    }

    package func exported(_ file: URL) -> (ref: String, version: Int)? {
        guard let path = NativeAgentWorkspaceRoot.relativePath(NativeAgentWorkspaceRoot.canonicalFileURL(file).path,
                                                               under: NativeAgentWorkspaceRoot.canonicalFileURL(root).path) else { return nil }
        let parts = path.split(separator: "/")
        guard parts.count >= 4, parts[1] == "out", parts[2].hasPrefix("v"), let version = Int(parts[2].dropFirst()) else { return nil }
        return (String(parts[0]), version)
    }

    package func version(at file: URL) throws -> Version? {
        let resolved = NativeAgentWorkspaceRoot.canonicalFileURL(file)
        let directory = resolved.deletingLastPathComponent()
        let ref = directory.lastPathComponent.lowercased()
        guard Self.isRef(ref), directory.deletingLastPathComponent().path.caseInsensitiveCompare(
            NativeAgentWorkspaceRoot.canonicalFileURL(root).path) == .orderedSame,
            try SenseSandboxProfile.containsResolved(directory, roots: [folder(ref)]) else { return nil }
        return try readMeta(ref)?.all.first { version in
            guard version.file.caseInsensitiveCompare(resolved.lastPathComponent) == .orderedSame else { return false }
            return try SenseSandboxProfile.containsResolved(resolved, roots: [url(ref, version)])
        }
    }

    public func board(_ ref: String, _ version: Version) throws -> BoardDocument {
        let file = url(ref, version)
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw CocoaError(.fileReadUnknown) }
        guard size <= MakePreviewFace.wordsLimit else {
            throw Refusal(reason: "board_too_large", message: "The board exceeds the 2 MB limit.")
        }
        return try standing(BoardDocument(String(contentsOf: file, encoding: .utf8)), on: ref, version)
    }

    func standing(_ document: BoardDocument, on ref: String, _ version: Version) -> BoardDocument {
        guard ref != Self.tableRef, BoardDocument.isBoard(type: Self.fileType(url(ref, version))) else { return document }
        var ordinary = document
        for index in ordinary.elements.indices { ordinary.elements[index].fields["item"] = nil }
        return ordinary
    }

    public static func isRef(_ ref: String) -> Bool {
        !ref.isEmpty && ref.count <= 40 && ref.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    private func checkedDestination(_ ref: String, file: String) throws -> URL {
        let dir = folder(ref).standardizedFileURL.resolvingSymlinksInPath()
        let destination = dir.appendingPathComponent(file).standardizedFileURL.resolvingSymlinksInPath()
        guard Self.isRef(ref), dir.deletingLastPathComponent().path == root.standardizedFileURL.resolvingSymlinksInPath().path,
              !file.isEmpty, !file.contains("/"), !file.contains("\\"), file != ".", file != "..",
              destination.deletingLastPathComponent().path == dir.path else {
            throw Refusal(reason: "invalid_metadata", message: "Make paths must stay inside their ref folder. Metadata was preserved.")
        }
        return destination
    }

    public func checkedFile(_ ref: String, _ version: Version) throws -> URL {
        _ = try checkedDestination(ref, file: version.file)
        return url(ref, version)
    }

    public func readMeta(_ ref: String) throws -> Meta? {
        guard Self.isRef(ref) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: checkedDestination(ref, file: "meta.json"))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        let meta = try JSONDecoder().decode(Meta.self, from: data)
        guard meta.ref == ref else {
            throw Refusal(reason: "invalid_metadata", message: "Make metadata names a different ref. Metadata was preserved.")
        }
        try validate(meta) { _ = try checkedDestination(ref, file: $0) }
        return meta
    }

    func validate(_ meta: Meta, file: (String) throws -> Void) throws {
        for made in [meta.versions, meta.takes ?? []] { try check(made, file: file) }
        guard Set(meta.versions.map(\.n)).isDisjoint(with: (meta.takes ?? []).map(\.n)) else {
            throw Refusal(reason: "invalid_metadata", message: "A Make number names both a version and a take. Metadata was preserved.")
        }
    }

    private func check(_ versions: [Version], file: (String) throws -> Void) throws {
        var previous = 0
        for version in versions {
            guard version.n > previous else {
                throw Refusal(reason: "invalid_metadata", message: "Make versions must have positive, increasing numbers. Metadata was preserved.")
            }
            previous = version.n
            let stem = "v\(version.n)"
            guard version.file == stem || (version.file.hasPrefix(stem + ".") && !version.file.hasSuffix(".")) else {
                throw Refusal(reason: "invalid_metadata", message: "Make version filenames must name their version. Metadata was preserved.")
            }
            if let name = version.filename {
                guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
                      (name as NSString).pathExtension.lowercased() == (version.file as NSString).pathExtension else {
                    throw Refusal(reason: "invalid_metadata", message: "Make's recorded filename must be a file of the version's type.")
                }
            }
            for kept in version.kept ?? [] where kept.name.isEmpty || [".", ".."].contains(kept.name) || kept.name.contains("/") {
                throw Refusal(reason: "invalid_metadata", message: "Make's kept sources must be plain file names. Metadata was preserved.")
            }
            try file(version.file)
        }
    }

    package func shelfRefs() throws -> [String]? {
        do { return try FileManager.default.contentsOfDirectory(atPath: root.path).filter(Self.isRef).sorted() }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    func shelfMember(_ ref: String) throws -> (meta: Meta, latest: Version) {
        let found = try readMeta(ref)
        guard let found, let latest = found.versions.last else {
            throw found?.takes == nil
                ? Refusal(reason: "metadata_missing", message: "No retained version metadata was found for \(ref).")
                : Refusal(reason: Self.unshown, message: "Nothing of \(ref) has been shown yet.")
        }
        return (found, latest)
    }

    public func newestMeta() throws -> Meta? {
        var newest: (meta: Meta, latest: Version)?
        var incomplete: Refusal?
        for ref in (try shelfRefs() ?? []) where ref != Self.tableRef {
            do {
                let member = try shelfMember(ref)
                if newest.map({ $0.latest.created < member.latest.created }) ?? true { newest = member }
            } catch let issue as Refusal where issue.reason == Self.unshown { continue }
            catch let issue as Refusal where issue.reason == "metadata_missing" {
                if incomplete == nil { incomplete = issue }
            }
        }
        if let newest { return newest.meta }
        if let incomplete { throw incomplete }
        return nil
    }

    @discardableResult
    public func add(_ file: URL, ref: String? = nil, prompt: String? = nil, model: String? = nil,
                    madeBy: String? = nil, jobID: String? = nil, peerID: String? = nil,
                    personEdit: PersonEdit? = nil, making: Making? = nil, coming: Coming = .init(), reason: Reason? = nil,
                    basis: Basis = .anew, keeping: Chosen) throws -> (ref: String, version: Version, appended: Bool) {
        let ref = ref?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard ref != Self.tableRef else { throw Refusal.tableDoor }
        if personEdit == nil { try Self.checkBytes(of: file) }
        return try CredentialFileLock.withLock(root) {
            var meta: Meta
            if ref.isEmpty {
                meta = try unused()
            } else {
                guard let found = try self.readMeta(ref) else {
                    throw Refusal(reason: "unknown_ref", message: "No Make ref is called \(ref). Leave ref out to start a new one.")
                }
                meta = found
            }
            if let personEdit, let made = meta.versions.first(where: { $0.personEdit == personEdit.id }) { return (meta.ref, made, false) }
            if let newest = meta.versions.last {
                let stands = Self.kindWord(type: Self.fileType(url(meta.ref, newest))), given = Self.kindWord(type: Self.fileType(file))
                guard stands == given else {
                    throw Refusal(reason: "another_kind", message: """
                        \(meta.ref) is a \(stands.lowercased()) and stays one; \(file.lastPathComponent) is a \(given.lowercased()), so it is a new piece. \
                        Leave ref out to start it. Nothing was written.
                        """)
                }
            }
            if let personEdit, ref.isEmpty || meta.versions.last?.n != personEdit.of {
                throw Refusal(reason: "version_superseded", message: """
                    Version \(personEdit.of), the one you changed, is not the newest of \(meta.ref) any more, so I saved nothing. \
                    The newest is the one to change.
                    """)
            }
            if personEdit == nil { try requireSeen(meta, basis: basis, kept: "Nothing was written.") }
            let coming = binding(file, coming, in: meta, editing: personEdit != nil)
            if let shown = try stand(file, in: &meta, prompt: prompt, model: model, making: making, coming: coming, reason: reason) {
                return (meta.ref, shown, true)
            }
            if let newest = meta.versions.last, coming.origin != nil,
               holds(meta.ref, newest, file),
               let stands = try lay(coming, on: newest.n, of: &meta) { return (meta.ref, stands, false) }
            if let reason { meta.reason = reason.laid(over: meta.reason) }
            let made = try append(file, meta: &meta, prompt: prompt, model: model, madeBy: madeBy, jobID: jobID, peerID: peerID,
                                  personEdit: personEdit, making: making, coming: coming, keeping: keeping)
            for source in making?.sources ?? [] {
                if let ref = source.ref, let version = source.version { landed(ref, version: version, .madeFrom) }
            }
            return (made.ref, made.version, true)
        }
    }

    package func remove(_ ref: String, basis: Basis = .anew) throws -> (StudioPiece, VerifiedPath.Trashed) {
        try CredentialFileLock.withLock(root) {
            guard ref != Self.tableRef else {
                throw Refusal(reason: "table_actions_required", message: "The table always stands: take things off it with piece.remove. Nothing was removed.")
            }
            guard let meta = try readMeta(ref) else {
                throw Refusal(reason: "unknown_ref", message: "No Make ref is called \(ref). Nothing was removed.")
            }
            try requireSeen(meta, basis: basis, kept: "Nothing was removed.")
            var piece = StudioPiece(ref: ref, path: folder(ref).path)
            piece.name = name(meta)
            piece.versionCount = meta.versions.count
            return (piece, try VerifiedPath.trash(folder(ref)))
        }
    }

    public func change(_ ref: String, by: String, keeping: Chosen, _ apply: (inout BoardDocument) throws -> Bool) throws -> (version: Version, document: BoardDocument)? {
        try CredentialFileLock.withLock(root) {
            var meta = try readMeta(ref) ?? Meta(ref: ref, versions: [])
            guard Self.isRef(ref), ref == Self.tableRef || !meta.versions.isEmpty else {
                throw Refusal(reason: "unknown_ref", message: "No board is called \(ref).")
            }
            let newest = meta.versions.last
            var contents = try newest.map { try self.contents(meta, $0) } ?? Contents(BoardDocument().text, form: .elements) { _ in [] }
            let before = contents.document
            var document = before
            guard try apply(&document) else { return nil }
            let earlier = Dictionary(uniqueKeysWithValues: before.elements.map { ($0.id, $0) })
            for index in document.elements.indices {
                let element = document.elements[index]
                if let old = earlier[element.id] {
                    var was = old.fields, now = element.fields
                    if was["crossedBy"] != nil || now["crossedBy"] != nil {
                        for key in ["crossed", "crossedBy"] { was[key] = nil; now[key] = nil }
                    }
                    if was != now { document.elements[index].fields["changedBy"] = .string(by) }
                } else { document.elements[index].fields["by"] = .string(by) }
            }
            contents.document = document
            let written = try contents.written(by: by)
            let limit = written.stamps == nil ? MakePreviewFace.wordsLimit : SheetTable.readLimit
            guard written.text.utf8.count <= limit else {
                throw Refusal(reason: "board_too_large", message: "That would take it past the \(limit / 1_000_000) MB limit. Nothing changed.")
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("make-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent(newest.map { $0.filename ?? $0.file } ?? ref + "." + BoardDocument.type)
            try Data(written.text.utf8).write(to: file)
            let edited = by == "owner" && ref != Self.tableRef ? newest?.n : nil
            let coming = binding(file, Coming(), in: meta, editing: true)
            return (try append(file, meta: &meta, coming: coming, hand: by, editOf: edited, written: written, keeping: keeping).version, contents.document)
        }
    }

    func write(_ meta: Meta, to file: URL? = nil) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try DurableFiles.writeDataAtomicDurable(encoder.encode(meta), to: file ?? checkedDestination(meta.ref, file: "meta.json"))
    }

    func append(_ file: URL, meta: inout Meta, prompt: String? = nil, model: String? = nil,
                madeBy: String? = nil, jobID: String? = nil, peerID: String? = nil,
                personEdit: PersonEdit? = nil, making: Making? = nil, coming: Coming = .init(), hand: String? = nil, editOf: Int? = nil,
                written: Written? = nil, shown: Bool = true, keeping: Chosen) throws -> (ref: String, version: Version) {
        let before = meta.versions.last
        let n = try meta.nextNumber()
        let ext = file.pathExtension.lowercased()
        var version = Version(n: n, file: ext.isEmpty ? "v\(n)" : "v\(n).\(ext)", filename: file.lastPathComponent,
                              prompt: prompt, model: model,
                              created: NativeTimestampFormat.sixDigitUTCOffset(Date()), madeBy: madeBy, jobID: jobID, peerID: peerID,
                              personEditOf: personEdit?.of ?? editOf, personEdit: personEdit?.id, making: making, hand: hand,
                              origin: origin(coming), changed: coming.changed, evidence: coming.evidence, pictures: coming.pictures)
        let dir = folder(meta.ref)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = try checkedDestination(meta.ref, file: version.file).deletingLastPathComponent().appendingPathComponent(version.file)
        let leavings = [copy, stampsFile(meta.ref, version), sourcesFolder(meta.ref, n)]
        for left in leavings where FileManager.default.fileExists(atPath: left.path) { try FileManager.default.removeItem(at: left) }
        var dropped: [Version] = []
        do {
            try FileManager.default.copyItem(at: file, to: copy)
            version.kept = try keep(coming.sources, beside: n, of: meta.ref)
            if let written, let stamps = written.stamps { try keep(written, stamps, of: version, in: meta) }
            else if shown { try followParts(meta, from: before, to: version) }
            if shown { meta.versions.append(version) } else { meta.takes = (meta.takes ?? []) + [version] }
            if version.personEditOf != nil { meta.byHand = n }
            if shown, meta.ref == Self.tableRef || ext == BoardDocument.viewType {
                dropped = Array(meta.versions.filter { ($0.file as NSString).pathExtension == ext }.dropLast(200)).filter { keeping[meta.ref]?.contains($0.n) != true && $0.n != meta.chosen }
                meta.versions.removeAll { dropped.contains($0) }
            }
            try write(meta)
        } catch let writeError {
            do {
                if try readMeta(meta.ref)?.made(n) != version {
                    for left in leavings where FileManager.default.fileExists(atPath: left.path) { try FileManager.default.removeItem(at: left) }
                }
            } catch { nativeLog("Make append cleanup: %@", error.localizedDescription) }
            throw writeError
        }
        for old in dropped {
            do {
                try FileManager.default.removeItem(at: checkedDestination(meta.ref, file: old.file))
                if old.kept != nil { try FileManager.default.removeItem(at: sourcesFolder(meta.ref, old.n)) }
            }
            catch { nativeLog("Make prune cleanup: %@", error.localizedDescription) }
        }
        return (meta.ref, version)
    }

}

extension MakeStudio {
    @MainActor
    @Observable
    public final class Shelf {
        private var metadata: [String: MakeStudio.Meta] = [:]
        private var refs: [String] = []
        public private(set) var newest: MakeStudio.Meta?
        public private(set) var loaded = false
        public private(set) var fault: String?
        package private(set) var incomplete: [String: String] = [:]
        private nonisolated let studio: MakeStudio
        private var watcher: FileChangeWatcher?
        private var armed: [URL] = []
        private var pending: Set<URL> = []
        private var refresh: Task<Void, Never>?
        private var lifecycle = UUID()
        private var stopped = false
        @ObservationIgnored private lazy var latest = LatestRead()
        private var measures: [String: Measure] = [:]

        public nonisolated init(dataRoot: URL) { studio = MakeStudio(dataRoot: dataRoot) }

        public func measure(_ ref: String, _ version: Version) -> Measure {
            measures[ref + "/" + version.file] ?? Measure(type: (version.file as NSString).pathExtension.lowercased())
        }

        public func promptToMakeAgain(_ ref: String, _ version: Version) -> String? {
            MakeStudio.imageTypes.contains(measure(ref, version).type) ? version.prompt : nil
        }

        public var allMetadata: [MakeStudio.Meta] {
            metadata.values.sorted {
                let left = $0.versions.last?.created ?? "", right = $1.versions.last?.created ?? ""
                return left == right ? $0.ref < $1.ref : left < right
            }
        }

        public func metadata(of refs: Set<String>) -> [String: MakeStudio.Meta] {
            Dictionary(uniqueKeysWithValues: refs.compactMap { ref in metadata[ref].map { (ref, $0) } })
        }

        public func start() {
            guard !stopped, !loaded else { return }
            changed(studio.root)
        }

        public func readAgain() async throws {
            guard !stopped else { return }
            pending.formUnion(refs.map(studio.metadataWatchKey))
            changed(studio.root)
            try await prepareCapture()
        }

        public func prepareCapture() async throws {
            start()
            if let refresh { await refresh.value }
            try Task.checkCancellation()
            if stopped { throw Refusal(reason: "make_stopped", message: "The Make shelf has closed.") }
            if let fault { throw Refusal(reason: "make_unavailable", message: fault) }
            guard loaded else { throw Refusal(reason: "make_unread", message: "The Make shelf has supplied no completed reading.") }
        }

        public func shutdown() -> Task<Void, Never> {
            stopped = true
            lifecycle = UUID()
            watcher?.cancel()
            watcher = nil
            armed = []
            pending.removeAll()
            let refreshDrain = refresh
            refreshDrain?.cancel()
            refresh = nil
            return Task.detached {
                await settle {
                    if let refreshDrain { await refreshDrain.value }
                }
            }
        }

        private func changed(_ path: URL) {
            guard !stopped else { return }
            pending.insert(path.standardizedFileURL)
            guard refresh == nil else { return }
            let lifecycle = self.lifecycle
            refresh = Task {
                defer { if self.lifecycle == lifecycle { refresh = nil } }
                while !Task.isCancelled, self.lifecycle == lifecycle, !pending.isEmpty {
                    let studio = self.studio
                    let changes = pending
                    pending.removeAll()
                    let recheck = fault != nil
                    let previous = metadata
                    let previousRefs = refs
                    let known = measures
                    _ = await latest.read({
                        let read = Task.detached(priority: .utility) {
                            var refs = previousRefs, fault: String?, incomplete: [String: String] = [:]
                            if recheck || changes.contains(studio.root.standardizedFileURL) {
                                do {
                                    try FileManager.default.createDirectory(at: studio.root, withIntermediateDirectories: true)
                                    guard let members = try studio.shelfRefs() else { throw CocoaError(.fileReadNoSuchFile) }
                                    refs = members
                                } catch {
                                    nativeLog("Make shelf: %@", error.localizedDescription)
                                    fault = "I couldn’t read the Make folder. This list may be out of date."
                                }
                            }
                            let membership = Set(refs)
                            var result = previous.filter { membership.contains($0.key) }
                            for ref in refs where result[ref] == nil || changes.contains(studio.metadataWatchKey(ref)) {
                                if Task.isCancelled { break }
                                do {
                                    result[ref] = try (ref == MakeStudio.tableRef ? studio.readMeta(ref) : studio.shelfMember(ref).meta)
                                } catch let issue as Refusal where issue.reason == MakeStudio.unshown {
                                    result[ref] = nil
                                } catch {
                                    result[ref] = nil
                                    nativeLog("Make item %@: %@", ref, error.localizedDescription)
                                    incomplete[ref] = "I couldn’t read the saved details for this item in Make."
                                }
                            }
                            let newest = result.values.lazy.filter { $0.ref != MakeStudio.tableRef }.max {
                                ($0.versions.last?.created ?? "", $0.ref) < ($1.versions.last?.created ?? "", $1.ref)
                            }
                            var measures: [String: Measure] = [:]
                            for meta in result.values where meta.ref != MakeStudio.tableRef {
                                for version in meta.all {
                                    if Task.isCancelled { break }
                                    let key = meta.ref + "/" + version.file
                                    if let read = known[key] { measures[key] = read } else { measures[key] = await MakeStudio.measure(studio.url(meta.ref, version)) }
                                }
                            }
                            return (result, refs, newest, fault, incomplete, measures)
                        }
                        return await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
                    }, publish: { fresh in
                        guard !Task.isCancelled, self.lifecycle == lifecycle else { return }
                        if fresh.5 != measures { measures = fresh.5 }
                        if fresh.0 != metadata { metadata = fresh.0 }
                        refs = fresh.1
                        if newest != fresh.2 { newest = fresh.2 }
                        fault = fresh.3
                        incomplete = fresh.4
                        loaded = true
                        rearm(studio)
                    })
                }
            }
        }

        private func rearm(_ studio: MakeStudio) {
            let paths = [studio.root.standardizedFileURL] + refs.sorted().map(studio.metadataWatchKey)
            guard paths != armed else { return }
            armed = paths
            watcher?.cancel()
            let lifecycle = self.lifecycle
            watcher = FileChangeWatcher(paths: paths) { [weak self] path in
                Task { @MainActor in
                    guard let self, self.lifecycle == lifecycle else { return }
                    self.changed(path)
                }
            }
            pending.formUnion(paths)
            changed(studio.root)
        }
    }

}
