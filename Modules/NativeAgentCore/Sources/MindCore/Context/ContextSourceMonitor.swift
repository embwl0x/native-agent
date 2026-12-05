import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ContextSourceMonitor.swift` | Filesystem watch lifecycle and source refresh |

public actor ContextSourceMonitor {
    public typealias DirectoryChangeSink = @Sendable (URL) async -> Void

    private let handler: DirectoryChangeSink
    private var watches: [URL: FileChangeWatcher] = [:]
    private let events: AsyncStream<URL>
    private let continuation: AsyncStream<URL>.Continuation
    private var delivery: Task<Void, Never>?
    private var stopped = false

    public init(handler: @escaping DirectoryChangeSink) {
        self.handler = handler
        (events, continuation) = AsyncStream.makeStream()
    }

    public func setDirectories(_ directories: [URL]) {
        guard !stopped else { return }
        if delivery == nil {
            delivery = Task { [events, handler] in
                for await directory in events {
                    guard !Task.isCancelled else { return }
                    await handler(directory)
                }
            }
        }
        let desired = Set(directories.map { $0.standardizedFileURL.resolvingSymlinksInPath() })
        for (directory, watch) in Array(watches) where !desired.contains(directory) {
            watch.cancel()
            watches[directory] = nil
        }
        for directory in desired.sorted(by: { $0.path < $1.path }) where watches[directory] == nil {
            watches[directory] = FileChangeWatcher(paths: [directory], eventHandler: { [continuation] path, _ in
                continuation.yield(path)
            })
        }
    }

    public func watchedDirectories() -> [URL] {
        watches.keys.sorted { $0.path < $1.path }
    }

    public func stop() async {
        stopped = true
        for watch in watches.values { watch.cancel() }
        watches.removeAll()
        continuation.finish()
        let active = delivery
        active?.cancel()
        await active?.value
        delivery = nil
    }
}
