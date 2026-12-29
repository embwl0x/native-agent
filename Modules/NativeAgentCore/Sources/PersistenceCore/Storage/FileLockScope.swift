import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `FileLockScope.swift` | Track exact held files along a call stack |

enum FileLockScope {
    private final class Hold: Sendable {
        private let sidecar: OwnedFD?
        private let turn: FileQueue.Turn

        init(_ turn: consuming FileQueue.Turn, sidecar: consuming OwnedFD?) {
            self.sidecar = consume sidecar
            self.turn = consume turn
        }
    }

    private final class Lease: Sendable {
        private struct Reference {
            weak var hold: Hold?
        }

        private let reference: Mutex<Reference>

        init(_ hold: Hold) {
            reference = Mutex(Reference(hold: hold))
        }

        var live: Hold? {
            reference.withLock { $0.hold }
        }
    }

    @TaskLocal private static var leases: [FileQueue.Key: Lease] = [:]

    static func withHeldLock<T>(on target: URL, _ body: () throws -> T) throws -> T? {
        guard !leases.isEmpty else { return nil }
        return try withHeldLock(at: FileQueue.Place(target).key, body)
    }

    static func withHeldLock<T>(at key: FileQueue.Key, _ body: () throws -> T) rethrows -> T? {
        guard let hold = leases[key]?.live else { return nil }
        defer { withExtendedLifetime(hold) {} }
        return .some(try body())
    }

    static func withHeldLock<T>(at key: FileQueue.Key, _ body: () async throws -> T) async rethrows -> T? {
        guard let hold = leases[key]?.live else { return nil }
        defer { withExtendedLifetime(hold) {} }
        return .some(try await body())
    }

    static func withAcquiredLock<T>(_ turn: consuming FileQueue.Turn, sidecar: consuming OwnedFD?, at key: FileQueue.Key,
                                    _ body: () throws -> T) rethrows -> T {
        let hold = Hold(consume turn, sidecar: consume sidecar)
        defer { withExtendedLifetime(hold) {} }
        return try $leases.withValue(leases.merging([key: Lease(hold)]) { $1 }, operation: body)
    }

    static func withAcquiredLock<T>(_ turn: consuming FileQueue.Turn, sidecar: consuming OwnedFD?, at key: FileQueue.Key,
                                    _ body: () async throws -> T) async rethrows -> T {
        let hold = Hold(consume turn, sidecar: consume sidecar)
        defer { withExtendedLifetime(hold) {} }
        return try await $leases.withValue(leases.merging([key: Lease(hold)]) { $1 }, operation: body)
    }
}
