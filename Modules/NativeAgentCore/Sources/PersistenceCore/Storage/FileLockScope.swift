import NativeAgentCore
import Synchronization
// Blueprint: | `FileLockScope.swift` | Track exact held file locks along a call stack |

enum FileLockScope {
    private final class Sidecar: Sendable {
        private let descriptor: OwnedFD

        init(_ descriptor: consuming OwnedFD) {
            self.descriptor = consume descriptor
        }
    }

    private final class Lease: Sendable {
        private struct Reference {
            weak var sidecar: Sidecar?
        }

        private let reference: Mutex<Reference>

        init(_ sidecar: Sidecar) {
            reference = Mutex(Reference(sidecar: sidecar))
        }

        var liveSidecar: Sidecar? {
            reference.withLock { $0.sidecar }
        }
    }

    @TaskLocal private static var leases: [String: Lease] = [:]

    static func withHeldLock<T>(at path: String, _ body: () throws -> T) rethrows -> T? {
        guard let sidecar = leases[path]?.liveSidecar else { return nil }
        defer { withExtendedLifetime(sidecar) {} }
        return .some(try body())
    }

    static func withHeldLock<T>(at path: String, _ body: () async throws -> T) async rethrows -> T? {
        guard let sidecar = leases[path]?.liveSidecar else { return nil }
        defer { withExtendedLifetime(sidecar) {} }
        return .some(try await body())
    }

    static func withAcquiredLock<T>(_ descriptor: consuming OwnedFD, at path: String, _ body: () throws -> T) rethrows -> T {
        try withLease(Sidecar(consume descriptor), at: path, body)
    }

    static func withAcquiredLock<T>(_ descriptor: consuming OwnedFD, at path: String, _ body: () async throws -> T) async rethrows -> T {
        try await withLease(Sidecar(consume descriptor), at: path, body)
    }

    private static func withLease<T>(_ sidecar: Sidecar, at path: String, _ body: () throws -> T) rethrows -> T {
        var scoped = leases
        scoped[path] = Lease(sidecar)
        defer { withExtendedLifetime(sidecar) {} }
        return try $leases.withValue(scoped, operation: body)
    }

    private static func withLease<T>(_ sidecar: Sidecar, at path: String, _ body: () async throws -> T) async rethrows -> T {
        var scoped = leases
        scoped[path] = Lease(sidecar)
        defer { withExtendedLifetime(sidecar) {} }
        return try await $leases.withValue(scoped, operation: body)
    }
}
