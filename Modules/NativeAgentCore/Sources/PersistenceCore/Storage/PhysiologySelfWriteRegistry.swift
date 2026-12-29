import Synchronization
import Foundation
import Darwin
import NativeAgentShared

// Blueprint: | `PhysiologySelfWriteRegistry.swift` | `PhysiologySelfWriteRegistry`: loop snapshots and bounded, descriptor-verified file mutation generations |

public final class PhysiologySelfWriteRegistry: Sendable {
    public static let shared = PhysiologySelfWriteRegistry()

    package struct FileGeneration: Equatable, Sendable {
        package let exists: Bool
        package let isDirectory: Bool
        let generation: UInt32
        package let size: Int64
        let modifiedNanoseconds: Int64
        package let mode: mode_t
        var changedNanoseconds: Int64
        package let inode: UInt64
        package var changedWithContent: Bool { changedNanoseconds == modifiedNanoseconds }

        package var membership: [Int64] {
            return isDirectory ? [Int64(bitPattern: inode)] : [Int64(bitPattern: inode), size, modifiedNanoseconds,
                Int64(mode), changedNanoseconds, Int64(generation)]
        }

        package static let absent = Self(exists: false, isDirectory: false, generation: 0, size: 0, modifiedNanoseconds: 0,
                                         mode: 0, changedNanoseconds: 0, inode: 0)

        package static func read(_ fd: Int32) -> Self? {
            var info = stat()
            return unsafe fstat(fd, &info) == 0 ? Self.from(info) : nil
        }

        package func afterRename(to target: VerifiedPath.Parent) -> Self? {
            var info = stat()
            guard unsafe fstatat(target.fd, target.name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT ? self : nil }
            var expected = self
            expected.changedNanoseconds = Self.from(info).changedNanoseconds
            return expected
        }

        package static func from(_ info: stat) -> Self {
            Self(exists: true, isDirectory: info.st_mode & S_IFMT == S_IFDIR, generation: info.st_gen,
                 size: Int64(info.st_size), modifiedNanoseconds: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000
                     + Int64(info.st_mtimespec.tv_nsec), mode: info.st_mode,
                 changedNanoseconds: Int64(info.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(info.st_ctimespec.tv_nsec),
                 inode: UInt64(info.st_ino))
        }
    }

    package typealias Echo = @Sendable (URL, FileGeneration) -> Void

    private struct Stamp: Sendable {
        let generation: FileGeneration
        let echo: Echo?
    }

    private struct State {
        var watched: [String: [URL]] = [:]
        var stamp: [String: [FileGeneration]] = [:]
        var pathStamps: [URL: Stamp] = [:]
        var mutations: [UUID: Mutation] = [:]
    }
    private let state = Mutex(State())
    private final class Mutation: Sendable {
        let paths: Set<URL>
        let done = ScopedWaiter()
        let confirmed = Mutex<[URL: FileGeneration]>([:])

        let echo: Echo?

        init(_ paths: [URL], echo: Echo?) {
            self.paths = Set(paths.map(\.standardizedFileURL))
            self.echo = echo
        }
    }

    public init() {}

    package func beginMutation(at paths: [URL], echo: Echo?) -> (id: UUID, release: () -> Void) {
        let id = UUID(), mutation = Mutation(paths, echo: echo)
        state.withLock { $0.mutations[id] = mutation }
        return (id, { [self] in
            state.withLock { _ = $0.mutations.removeValue(forKey: id) }
            mutation.done.resume()
        })
    }

    package enum Confirmation {
        case matched, concurrentWrite, unreadable

        package var receipt: [String: JSONValue] {
            switch self {
            case .matched: [:]
            case .concurrentWrite: ["concurrent_write": .bool(true)]
            case .unreadable: ["write_observation": .string("unavailable")]
            }
        }
    }

    package func confirm(_ expected: FileGeneration?, at path: URL, mutation: UUID, concurrent: Bool = false, stamp: Bool = true) -> Confirmation {
        let url = path.standardizedFileURL
        return state.withLock { state in
            guard !concurrent, let expected, let observed = Self.generation(of: url) else {
                state.pathStamps[url] = nil
                return concurrent ? .concurrentWrite : .unreadable
            }
            guard observed == expected else {
                state.pathStamps[url] = nil
                return .concurrentWrite
            }
            if stamp && expected.isDirectory {
                state.pathStamps[url] = nil
            } else if stamp {
                if state.pathStamps.count >= 1024, state.pathStamps[url] == nil, let first = state.pathStamps.keys.first {
                    state.pathStamps[first] = nil
                }
                state.pathStamps[url] = Stamp(generation: expected, echo: state.mutations[mutation]?.echo)
                state.mutations[mutation]?.confirmed.withLock { $0[url] = expected }
            }
            return .matched
        }
    }

    package struct Observation: Sendable {
        package let generation: FileGeneration?
        package let isSelfWrite: @Sendable () async -> Bool
    }

    package func observe(_ path: URL, noFollow: Bool) -> Observation {
        let url = path.standardizedFileURL
        return state.withLock { state in
            let generation: FileGeneration?
            if noFollow {
                do { generation = try VerifiedPath.entryMetadata(url).map(FileGeneration.from) ?? .absent }
                catch { generation = nil }
            } else {
                generation = Self.generation(of: url)
            }
            if let generation, let stamp = state.pathStamps[url], stamp.generation == generation {
                return Observation(generation: generation) {
                    stamp.echo?(url, generation)
                    return true
                }
            }
            state.pathStamps[url] = nil
            let pending = state.mutations.values.filter { $0.paths.contains(url) }
            return Observation(generation: generation) {
                guard let generation else { return false }
                for mutation in pending {
                    await mutation.done.park()
                    if mutation.confirmed.withLock({ $0[url] == generation }) {
                        mutation.echo?(url, generation)
                        return true
                    }
                }
                return false
            }
        }
    }

    public func register(loopId: String, paths: [URL]) {
        let normalized = paths.map(\.standardizedFileURL)
        state.withLock { state in
            state.watched[loopId] = normalized
            state.stamp.removeValue(forKey: loopId)
        }
    }

    public func stampAfterTick(loopId: String) {
        let paths = state.withLock { $0.watched[loopId] }
        guard let paths, !paths.isEmpty else { return }
        let generations = paths.compactMap(Self.generation(of:))
        state.withLock { state in
            guard state.watched[loopId] == paths else { return }
            state.stamp[loopId] = generations.count == paths.count ? generations : nil
        }
    }

    public func isSelfWriteEcho(loopId: String) -> Bool {
        let (paths, previous) = state.withLock { ($0.watched[loopId], $0.stamp[loopId]) }
        guard let paths, let previous, previous.count == paths.count else { return false }
        let current = paths.compactMap(Self.generation(of:))
        guard !current.contains(where: \.isDirectory) else { return false }
        return current == previous
    }

    public func clear(loopId: String) {
        state.withLock { state in
            state.watched.removeValue(forKey: loopId)
            state.stamp.removeValue(forKey: loopId)
        }
    }

    private static func generation(of url: URL) -> FileGeneration? {
        var info = stat()
        guard unsafe lstat(url.path, &info) == 0 else {
            return errno == ENOENT ? .absent : nil
        }
        return .from(info)
    }
}
