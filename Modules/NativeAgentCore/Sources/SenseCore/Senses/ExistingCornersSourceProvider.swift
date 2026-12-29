import Synchronization
import Foundation
import Darwin
import PersistenceCore
import NativeAgentCore
// Blueprint: | `ExistingCornersSourceProvider.swift` | Reads and watches existing corner sources |

public struct ExistingCornersSourceProvider: SenseNativePageSource, SenseSourceWatchingProvider, SenseWatchReporting {
    package static let fileWatchMemberLimit = 8_000
    private let readMaterial: @Sendable (SenseCorner, String?, SenseReadOperation) async throws -> SenseMaterial
    private let readPage: @Sendable (SenseCorner, String?, SenseReadOperation) async throws -> NativePage
    private let readChanges: (@Sendable (SenseCorner, String?, SenseReadOperation) async throws -> AsyncStream<SenseSourceChange>)?
    private let reportWatches: (@Sendable () async -> [SenseLiveWatch])?

    public init(
        readMaterial: @escaping @Sendable (SenseCorner, String?, SenseReadOperation) async throws -> SenseMaterial,
        readPage: @escaping @Sendable (SenseCorner, String?, SenseReadOperation) async throws -> NativePage,
        readChanges: (@Sendable (SenseCorner, String?, SenseReadOperation) async throws -> AsyncStream<SenseSourceChange>)? = nil,
        reportWatches: (@Sendable () async -> [SenseLiveWatch])? = nil
    ) {
        self.readMaterial = readMaterial
        self.readPage = readPage
        self.readChanges = readChanges
        self.reportWatches = reportWatches
    }

    public func liveWatches() async -> [SenseLiveWatch] { await reportWatches?() ?? [] }

    public func material(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> SenseMaterial {
        try await readMaterial(corner, address, operation)
    }

    public func page(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> NativePage {
        try await readPage(corner, address, operation)
    }

    package static func watchPath(_ requested: String, dataRoot: URL) -> URL {
        let workspace = NativeAgentWorkspaceRoot.resolve(dataRoot: dataRoot)
        return NativeAgentWorkspaceRoot.fixedAliasURL(
            NativeAgentWorkspaceRoot.fileCandidate(requested, relativeTo: workspace, workspaceRoot: workspace))
    }

    @concurrent public func changes(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> AsyncStream<SenseSourceChange> {
        if case .site = corner, let readChanges { return try await readChanges(corner, address, operation) }
        if case .app = corner {
            guard let readChanges else {
                throw SenseFailure(code: "source_unavailable", message: "This app corner has no accessibility event source.")
            }
            return try await readChanges(corner, address, operation)
        }
        guard case .fileKind = corner, let address else {
            throw SenseFailure(code: "unsupported", message: "This corner has no event-backed source watch.")
        }
        let requested: String
        if address.hasPrefix("{") {
            guard case .object(let fields) = try JSONValue.parse(Data(address.utf8)),
                  case .string(let value)? = fields["path"] else {
                throw SenseFailure(code: "source_unavailable", message: "A file watch needs its requested path.")
            }
            requested = value
        } else { requested = address }
        let path = NativeAgentWorkspaceRoot.fileSpelling(requested)
        guard path.hasPrefix("/") else {
            throw SenseFailure(code: "source_unavailable", message: "A file watch needs an absolute path.")
        }
        let root = URL(fileURLWithPath: path)
        let watch = FileObservation(root: root)
        return AsyncStream(unfolding: {
            await watch.next {
                try await self.material(for: corner, address: root.path, operation: operation.observing())
            }
        })
    }

    private actor FileObservation {
        let root: URL
        var events: FileChangeEvents
        var watched: Set<URL>
        var emittedIdentity: [String: [Int64]]?
        var emittedSkippedLinks = 0
        var initial = true
        var closed = false

        init(root: URL) {
            self.root = root
            let paths = [root, root.deletingLastPathComponent()]
            events = FileChangeEvents(paths: paths, emitInitial: false, observingGenerationAt: root, noFollow: true)
            watched = Set(paths)
        }

        func next(read: @Sendable () async throws -> SenseMaterial) async -> SenseSourceChange? {
            while !closed && !Task.isCancelled {
                let edge: FileChangeEvents.Change?
                if initial {
                    initial = false
                    guard await events.waitUntilArmed() else {
                        closed = true
                        return Task.isCancelled ? nil : .unavailable(armingFailure(events, "File observation could not be armed"))
                    }
                    edge = nil
                } else {
                    var iterator = events.stream.makeAsyncIterator()
                    guard let change = await iterator.nextChange() else {
                        closed = true
                        return Task.isCancelled ? nil : .unavailable(armingFailure(events, "File observation ended"))
                    }
                    edge = change
                }
                do {
                    let before = Result { try ExistingCornersSourceProvider.fileGeneration(root) }
                    let material = try await read()
                    guard case .file(let admittedPath, let bytes, _) = material,
                          URL(fileURLWithPath: admittedPath).standardizedFileURL.path == root.standardizedFileURL.path else {
                        throw SenseFailure(code: "source_unavailable", message: "File observation must retain its requested path.")
                    }
                    let generation = try ExistingCornersSourceProvider.fileGeneration(root)
                    guard generation.exists, try before.get() == generation, generation.mode & S_IFMT != S_IFLNK,
                          generation.isDirectory || generation.size == Int64(bytes) else {
                        throw SenseFailure(code: "source_unavailable", message: "The watched path changed during its read: \(root.path).")
                    }
                    let parent = root.deletingLastPathComponent()
                    var membership = try ExistingCornersSourceProvider.fileIdentity(root, generation: generation)
                    var armedPaths = watched
                    var replacement: FileChangeEvents?
                    while true {
                        guard try ExistingCornersSourceProvider.fileGeneration(root) == generation else {
                            throw SenseFailure(code: "source_unavailable", message: "The watched path changed during its read: \(root.path).")
                        }
                        let paths = Set(membership.files.keys).union([parent])
                        if paths == armedPaths { break }
                        let next = FileChangeEvents(paths: Array(paths), emitInitial: false, observingGenerationAt: root, noFollow: true)
                        guard await next.waitUntilArmed() else {
                            let failure = armingFailure(next, "File membership observation could not be armed")
                            next.cancel()
                            throw failure
                        }
                        try Task.checkCancellation()
                        membership = try ExistingCornersSourceProvider.fileIdentity(root, generation: generation)
                        replacement = next
                        armedPaths = paths
                    }
                    if let replacement {
                        events.cancel(); events = replacement; watched = armedPaths
                    }
                    guard events.isArmed else {
                        throw armingFailure(events, "File observation ended during the read")
                    }
                    let identity = Dictionary(uniqueKeysWithValues: membership.files.map { ($0.key.path, $0.value) })
                    if identity != emittedIdentity || membership.skippedLinks != emittedSkippedLinks || edge?.mixed == true {
                        emittedIdentity = identity
                        emittedSkippedLinks = membership.skippedLinks
                        let matchingEdge = edge?.observation?.generation == generation || edge?.mixed == true ? edge : nil
                        return .changed(material, file: .init(files: identity, isDirectory: generation.isDirectory,
                            skippedLinks: membership.skippedLinks, events: events), edge: matchingEdge)
                    }
                } catch {
                    guard !Task.isCancelled else { return nil }
                    if let failure = error as? SenseFailure, failure.code == "source_absent" {
                        guard (try? ExistingCornersSourceProvider.fileGeneration(root)) == .absent else {
                            emittedIdentity = nil
                            return .unavailable(.init(code: "source_unavailable", message: "Watched absence could not be confirmed at \(root.path)."))
                        }
                        guard events.isArmed else {
                            emittedIdentity = nil
                            return .unavailable(armingFailure(events, "File observation ended while checking absence"))
                        }
                        var absenceEdge = edge
                        if edge?.observation?.generation?.exists == true { absenceEdge?.mixed = true }
                        emittedIdentity = [:]
                        emittedSkippedLinks = 0
                        return .absent(edge: absenceEdge, events: events)
                    }
                    emittedIdentity = nil
                    return .unavailable((error as? SenseFailure) ?? .init(code: "source_unavailable", message: error.localizedDescription))
                }
            }
            return nil
        }

        private func armingFailure(_ events: FileChangeEvents, _ detail: String) -> SenseFailure {
            .init(code: "source_unavailable", message: events.armingFailure?.localizedDescription ?? "\(detail) at \(root.path).")
        }
    }

    public static func postWatchFailure(_ error: Error, corner: SenseCorner, address: String, observationID: String?, what: String) async {
        do {
            guard let record = try await SensesHub.shared.registry?.sense(for: corner), record.status == .on else { return }
            await SenseNewsBoard.shared.post(SenseNews(senseID: record.id, version: record.version, address: address,
                summary: "\(what) news unavailable: \(ContextSecretContentPolicy.redactedFragment(error.localizedDescription))",
                at: Date(), observationID: observationID, whose: []))
        } catch {
            await SenseNewsBoard.shared.post(SenseNews(senseID: "sense-registry", version: 1,
                address: corner.key, summary: error.localizedDescription, at: Date(), whose: []))
        }
    }

    private static func fileGeneration(_ url: URL) throws -> PhysiologySelfWriteRegistry.FileGeneration {
        do { return try VerifiedPath.entryMetadata(url).map(PhysiologySelfWriteRegistry.FileGeneration.from) ?? .absent }
        catch let failure as VerifiedPath.Failure {
            throw SenseFailure(code: "source_unavailable", message: "File identity is unreadable at \(url.path): \(failure.message).")
        }
    }

    private static func fileIdentity(_ root: URL, generation: PhysiologySelfWriteRegistry.FileGeneration) throws
        -> (files: [URL: [Int64]], skippedLinks: Int) {
        var files = [root: generation.membership]
        var skippedLinks = 0
        func unreadable(_ path: URL) -> SenseFailure {
            SenseFailure(code: "source_unavailable", message: "Could not read the watched folder completely at \(path.path).")
        }
        func visit(_ fd: Int32, at path: URL, expected: PhysiologySelfWriteRegistry.FileGeneration) throws {
            guard let stream = unsafe fdopendir(fd) else {
                close(fd)
                throw unreadable(path)
            }
            defer { unsafe closedir(stream) }
            guard PhysiologySelfWriteRegistry.FileGeneration.read(fd) == expected else { throw unreadable(path) }
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let entry = unsafe readdir(stream) else {
                    guard errno == 0, PhysiologySelfWriteRegistry.FileGeneration.read(fd) == expected else { throw unreadable(path) }
                    return
                }
                var raw = unsafe entry.pointee.d_name
                let name = withUnsafePointer(to: &raw) {
                    unsafe $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { unsafe String(validatingCString: $0) }
                }
                guard let name else { throw unreadable(path) }
                guard name != ".", name != ".." else { continue }
                guard files.count - 1 + skippedLinks < fileWatchMemberLimit else {
                    throw SenseFailure(code: "material_too_large", message: "The watched folder exceeds \(fileWatchMemberLimit) entries.")
                }
                let child = path.appendingPathComponent(name, isDirectory: false)
                var info = stat()
                guard unsafe fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw unreadable(child) }
                let identity = PhysiologySelfWriteRegistry.FileGeneration.from(info)
                switch identity.mode & S_IFMT {
                case S_IFLNK:
                    skippedLinks += 1
                case S_IFREG, S_IFDIR:
                    files[child] = identity.membership
                    if identity.isDirectory {
                        let directory = unsafe openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        guard directory >= 0 else { throw unreadable(child) }
                        try visit(directory, at: child, expected: identity)
                    }
                default:
                    throw SenseFailure(code: "source_denied", message: "The watched folder contains an unsupported entry at \(child.path).")
                }
            }
        }
        if generation.isDirectory {
            let fd: Int32
            do { fd = try VerifiedPath.open(root, flags: O_RDONLY | O_DIRECTORY) }
            catch let failure as VerifiedPath.Failure {
                throw SenseFailure(code: "source_unavailable", message: "Cannot open the watched folder at \(root.path): \(failure.message).")
            }
            try visit(fd, at: root, expected: generation)
        }
        return (files, skippedLinks)
    }

    public static func packageManifest(_ root: URL) throws -> [(url: URL, isFile: Bool)] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        var traversalFailed = false
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, _ in traversalFailed = true; return false }) else {
            throw SenseFailure(code: "source_unavailable", message: "Sense document package is unavailable.")
        }
        var members: [(url: URL, isFile: Bool)] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true else {
                throw SenseFailure(code: "source_denied", message: "Sense document packages cannot contain symbolic links.")
            }
            guard values.isRegularFile == true || values.isDirectory == true else {
                throw SenseFailure(code: "source_denied", message: "Sense document package contains unsupported members.")
            }
            guard members.count < 8_000 else {
                throw SenseFailure(code: "input_limit", message: "Sense document package exceeds its member limit.")
            }
            members.append((url, values.isRegularFile == true))
        }
        guard !traversalFailed else {
            throw SenseFailure(code: "source_unavailable", message: "Sense document package could not be read completely.")
        }
        return members
    }

}
