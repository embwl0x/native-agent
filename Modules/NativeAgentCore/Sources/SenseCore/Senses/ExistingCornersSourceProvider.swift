import Synchronization
import Foundation
import Darwin
import PersistenceCore
import NativeAgentCore
// Blueprint: | `ExistingCornersSourceProvider.swift` | Reads and watches existing corner sources |

public struct ExistingCornersSourceProvider: SenseNativePageSource, SenseSourceWatchingProvider, SenseWatchReporting {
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
        // JSON read addresses and wake paths resolve to one identity; membership still requires material's read gates.
        let path: String
        if address.hasPrefix("{") {
            guard case .object(let fields) = try JSONValue.parse(Data(address.utf8)),
                  case .string(let value)? = fields["path"] else {
                throw SenseFailure(code: "source_unavailable", message: "A file watch needs its requested path.")
            }
            path = value
        } else if let url = URL(string: address), url.isFileURL { path = url.path }
        else { path = NSString(string: address).expandingTildeInPath }
        guard path.hasPrefix("/") else {
            throw SenseFailure(code: "source_unavailable", message: "A file watch needs an absolute path.")
        }
        let root = URL(fileURLWithPath: path)
        let watch = FileObservation(root: root)
        return AsyncStream(unfolding: {
            await watch.next {
                try await self.material(for: corner, address: address, operation: operation)
            }
        })
    }

    private actor FileObservation {
        let root: URL
        var events: FileChangeEvents
        var watched: Set<URL>
        var emittedIdentity: [String: [Int64]]?
        var initial = true
        var closed = false

        init(root: URL) {
            self.root = root
            let paths = [root, root.deletingLastPathComponent()]
            events = FileChangeEvents(paths: paths, emitInitial: false, observingGenerationAt: root)
            watched = Set(paths)
        }

        func next(read: @Sendable () async throws -> SenseMaterial) async -> SenseSourceChange? {
            while !closed && !Task.isCancelled {
                let edge: FileChangeEvents.Change?
                if initial {
                    initial = false
                    guard await events.waitUntilArmed() else {
                        closed = true
                        return Task.isCancelled ? nil : .unavailable(.init(code: "source_unavailable", message: "File observation could not be armed for \(root.path)."))
                    }
                    edge = nil
                } else {
                    var iterator = events.stream.makeAsyncIterator()
                    guard let change = await iterator.nextChange() else {
                        closed = true
                        return Task.isCancelled ? nil : .unavailable(.init(code: "source_unavailable",
                            message: "File observation ended for \(root.path); a part/catalog change can register it again."))
                    }
                    edge = change
                }
                do {
                    let material = try await read()
                    guard case .file(let admittedPath, _, _) = material,
                          URL(fileURLWithPath: admittedPath).standardizedFileURL.path == root.standardizedFileURL.path else {
                        throw SenseFailure(code: "source_unavailable", message: "File observation must retain its requested path.")
                    }
                    let nextPaths = try ExistingCornersSourceProvider.watchPaths(root)
                    if Set(nextPaths) != watched {
                        let next = FileChangeEvents(paths: nextPaths, emitInitial: false, observingGenerationAt: root)
                        guard await next.waitUntilArmed() else {
                            next.cancel()
                            throw SenseFailure(code: "source_unavailable", message: "File membership observation could not be armed for \(root.path).")
                        }
                        guard !Task.isCancelled else { next.cancel(); return nil }
                        events.cancel(); events = next; watched = Set(nextPaths)
                    }
                    let identity = try ExistingCornersSourceProvider.fileIdentity(root, observed: edge?.observation?.generation)
                    if identity != emittedIdentity || edge?.mixed == true {
                        emittedIdentity = identity
                        return .changed(material, files: identity, edge: edge)
                    }
                } catch {
                    guard !Task.isCancelled else { return nil }
                    if let failure = error as? SenseFailure, failure.code == "source_absent" {
                        emittedIdentity = [:]
                        return .absent(edge: edge)
                    }
                    emittedIdentity = nil
                    return .unavailable((error as? SenseFailure) ?? .init(code: "source_unavailable", message: error.localizedDescription))
                }
            }
            return nil
        }
    }

    /// Report failure in the news before ending the event stream.
    public static func postWatchFailure(_ error: Error, corner: SenseCorner, address: String, observationID: String?, what: String) async {
        do {
            guard let record = try await SensesHub.shared.registry?.sense(for: corner), record.status == .on else { return }
            await SenseNewsBoard.shared.post(SenseNews(senseID: record.id, version: record.version, address: address,
                summary: "\(what) news unavailable: \(ContextSecretContentPolicy.redactedFragment(error.localizedDescription))",
                at: Date(), observationID: observationID))
        } catch {
            await SenseNewsBoard.shared.post(SenseNews(senseID: "sense-registry", version: 1,
                address: corner.key, summary: error.localizedDescription, at: Date()))
        }
    }

    private static func watchPaths(_ root: URL) throws -> [URL] {
        let directory = try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        return [root, root.deletingLastPathComponent()] + (directory ? try packageManifest(root,
            symlinkMessage: "A watched document package cannot contain symbolic links.",
            memberFailure: SenseFailure(code: "material_too_large", message: "The document package has too many watched members.")).map(\.url) : [])
    }

    private static func fileIdentity(_ root: URL, observed: PhysiologySelfWriteRegistry.FileGeneration?) throws -> [String: [Int64]] {
        func stamp(_ url: URL) throws -> [Int64] {
            var info = stat()
            guard unsafe lstat(url.path, &info) == 0 else {
                throw SenseFailure(code: "source_unavailable", message: "File identity is unreadable at \(url.path) (errno \(errno)).")
            }
            return PhysiologySelfWriteRegistry.FileGeneration.from(info).membership
        }
        let directory = try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        if !directory, let observed { return observed.exists ? [root.path: observed.membership] : [:] }
        var result = [root.path: try stamp(root)]
        if directory {
            for member in try packageManifest(root) { result[member.url.path] = try stamp(member.url) }
        }
        return result
    }

    /// Watching and delivery share the 8,000-member bound, including watched directories; only regular files may be archived.
    public static func packageManifest(_ root: URL, symlinkMessage: String = "Sense document packages cannot contain symbolic links.",
                                memberFailure: SenseFailure = SenseFailure(
                                    code: "input_limit",
                                    message: "Sense document package exceeds its member limit."
                                )) throws -> [(url: URL, isFile: Bool)] {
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
                throw SenseFailure(code: "source_denied", message: symlinkMessage)
            }
            guard values.isRegularFile == true || values.isDirectory == true else {
                throw SenseFailure(code: "source_denied", message: "Sense document package contains unsupported members.")
            }
            guard members.count < 8_000 else { throw memberFailure }
            members.append((url, values.isRegularFile == true))
        }
        guard !traversalFailed else {
            throw SenseFailure(code: "source_unavailable", message: "Sense document package could not be read completely.")
        }
        return members
    }

}
