import CoreServices
import Dispatch
import Foundation
import Synchronization
// Blueprint: | `SharedFolderEvents.swift` | `SharedFolderEvents`: macOS's own record of what changed under one folder, from the last event held, with this app's own writes left out, and when the folder itself went |

final class SharedFolderEvents: Sendable {
    struct Change: Sendable {
        let path: String
        let flags: FSEventStreamEventFlags

        func has(_ flag: Int) -> Bool { flags & FSEventStreamEventFlags(flag) != 0 }
    }

    struct Batch: Sendable {
        var changes: [Change] = []
        var through: UInt64 = 0
        var went = false

        mutating func take(_ later: Batch) {
            changes += later.changes
            through = max(through, later.through)
            went = went || later.went
        }
    }

    private final class Sink: Sendable {
        let feed: AsyncStream<Batch>.Continuation

        init(_ feed: AsyncStream<Batch>.Continuation) { self.feed = feed }

        func receive(count: Int, paths: UnsafeMutableRawPointer, flags: UnsafePointer<FSEventStreamEventFlags>,
                     ids: UnsafePointer<FSEventStreamEventId>) {
            let paths = unsafe UnsafeBufferPointer(start: paths.assumingMemoryBound(to: UnsafePointer<CChar>.self), count: count)
            let flags = unsafe UnsafeBufferPointer(start: flags, count: count)
            let ids = unsafe UnsafeBufferPointer(start: ids, count: count)
            var changes: [Change] = [], through: UInt64 = 0
            for index in 0..<count {
                unsafe changes.append(Change(path: String(cString: paths[index]), flags: flags[index]))
                through = unsafe max(through, ids[index])
            }
            feed.yield(Batch(changes: changes, through: through,
                             went: changes.contains { $0.has(kFSEventStreamEventFlagRootChanged) || $0.has(kFSEventStreamEventFlagUnmount) }))
        }
    }

    @safe private struct Handle: @unchecked Sendable { let stream: FSEventStreamRef }

    let batches: AsyncStream<Batch>
    let from: UInt64
    private let feed: AsyncStream<Batch>.Continuation
    private let handle: Mutex<Handle?>

    init?(folder: String, since: UInt64?, gathering: CFTimeInterval = 30) {
        let pair = AsyncStream<Batch>.makeStream()
        let current = FSEventsGetCurrentEventId()
        let start = since.map { min($0, current) } ?? current
        let sink = Sink(pair.continuation)
        var context = unsafe FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(sink).toOpaque(), retain: { info in
            guard let info = unsafe info else { return nil }
            _ = unsafe Unmanaged<Sink>.fromOpaque(info).retain()
            return unsafe info
        }, release: { info in
            if let info = unsafe info { unsafe Unmanaged<Sink>.fromOpaque(info).release() }
        }, copyDescription: nil)
        let options = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf
            | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = unsafe FSEventStreamCreate(nil, { _, info, count, paths, flags, ids in
            let paths: UnsafeMutableRawPointer? = unsafe paths
            if let info = unsafe info, let paths = unsafe paths {
                unsafe Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue().receive(count: count, paths: paths, flags: flags, ids: ids)
            }
        }, &context, [folder] as CFArray, start, gathering, options) else { return nil }
        withExtendedLifetime(sink) {}
        unsafe FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "com.nativeagent.senses.shared-folder", qos: .utility))
        guard unsafe FSEventStreamStart(stream) else {
            unsafe FSEventStreamInvalidate(stream)
            unsafe FSEventStreamRelease(stream)
            return nil
        }
        batches = pair.stream
        feed = pair.continuation
        from = start
        handle = unsafe Mutex(Handle(stream: stream))
    }

    func cancel() {
        guard let held = handle.withLock({ $0.take() }) else { return }
        unsafe FSEventStreamStop(held.stream)
        unsafe FSEventStreamInvalidate(held.stream)
        unsafe FSEventStreamRelease(held.stream)
        feed.finish()
    }

    deinit { cancel() }
}
