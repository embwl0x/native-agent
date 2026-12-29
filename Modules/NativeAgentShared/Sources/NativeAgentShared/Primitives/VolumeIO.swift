import Darwin
import Foundation
// Blueprint: | `VolumeIO.swift` | Serial off-pool filesystem work, with whole-archive hashing and the listing of copies each on its own lane; issued writes own physical completion |

public enum VolumeIO {
    public enum Lane: Sendable { case shared, archives, copies }

    private static let shared = DispatchQueue(label: "NativeAgent.volume-io", qos: .utility)
    private static let archives = DispatchQueue(label: "NativeAgent.volume-io.archives", qos: .utility)
    private static let copies = DispatchQueue(label: "NativeAgent.volume-io.copies", qos: .utility)

    private static func queue(_ lane: Lane) -> DispatchQueue {
        switch lane {
        case .shared: shared
        case .archives: archives
        case .copies: copies
        }
    }

    public static func run<T: Sendable>(
        on lane: Lane = .shared,
        budget: OperationWaitBudget = .init(),
        onFinish: @escaping @Sendable () -> Void = {},
        _ body: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let result = ContinuationOnce<Result<T, Error>>()
        if Task.isCancelled || budget.expired {
            result.resume(.failure(budget.cancellationError))
        }
        queue(lane).async {
            defer { onFinish() }
            guard result.isPending else { return }
            let outcome = Result { try body() }
            if !result.resume(outcome) {
                let state = switch outcome { case .success: "completed"; case .failure: "failed" }
                NSLog("[VolumeIO] issued filesystem operation %@ after its caller stopped waiting; reconcile its destination before replay", state)
            }
        }
        return try await result.wait(budget: budget, cancellingWith: .failure(budget.cancellationError)).get()
    }

    public static func result<T: Sendable>(budget: OperationWaitBudget = .init(), _ body: @escaping @Sendable () throws -> T) async -> Result<T, Error> {
        do { return .success(try await run(budget: budget, body)) }
        catch { return .failure(error) }
    }

    public static func isFull(_ error: any Error, including matches: (any Error) -> Bool = { _ in false }) -> Bool {
        var cause: (any Error)? = error
        var seen = Set<ObjectIdentifier>()
        while let current = cause {
            if matches(current) { return true }
            let ns = current as NSError
            if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError { return true }
            if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) || ns.code == Int(EDQUOT) { return true }
            guard seen.insert(ObjectIdentifier(ns)).inserted else { break }
            cause = ns.userInfo[NSUnderlyingErrorKey] as? any Error
        }
        return false
    }

    public static func requireReadyForReading(_ url: URL) throws {
        var info = stat()
        guard unsafe stat(url.path, &info) == 0 else {
            if errno == ENOENT { throw CocoaError(.fileReadNoSuchFile) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnsupportedScheme) }
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "\(url.lastPathComponent) has not downloaded. Its bytes were not read; allow its sync owner to finish before reading again."])
        }
    }

    public static func contents(of url: URL, options: Data.ReadingOptions = []) throws -> Data {
        try requireReadyForReading(url)
        return try Data(contentsOf: url, options: options)
    }
}
