import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ContextSourceEventCoalescer.swift` | Coalesces exact source changes under a held refresh |

public actor ContextSourceEventCoalescer {
    public typealias DirtyDirectoriesSink = @Sendable (Set<URL>) async -> Void

    private let delay: Duration
    private let handler: DirtyDirectoriesSink
    private var dirtyDirectories: Set<URL> = []
    private var timer = StoreReloadDebouncer.Timer()
    private var activeFlush: Task<Void, Never>?
    private var closed = false

    public init(
        delay: Duration = .milliseconds(150),
        handler: @escaping DirtyDirectoriesSink
    ) {
        self.delay = max(.zero, delay)
        self.handler = handler
    }

    public func enqueue(_ directory: URL) {
        guard !closed else { return }
        dirtyDirectories.insert(directory.standardizedFileURL)
        timer.schedule(delay: delay) { [weak self] expectedGeneration in
            await self?.scheduledFlushFired(expectedGeneration)
        }
    }

    public func flush() async {
        guard !closed else { return }
        timer.cancel()
        await activeFlush?.value
        deliverDirtyDirectories()
        await activeFlush?.value
    }

    private func scheduledFlushFired(_ expectedGeneration: UInt64) {
        guard !closed, timer.take(expectedGeneration) else { return }
        deliverDirtyDirectories()
    }

    private func deliverDirtyDirectories() {
        guard !closed, activeFlush == nil else { return }
        let directories = dirtyDirectories
        dirtyDirectories.removeAll()
        guard !directories.isEmpty else { return }
        activeFlush = Task {
            if !Task.isCancelled { await handler(directories) }
            activeFlush = nil
            if !timer.isPending { deliverDirtyDirectories() }
        }
    }

    public func cancel() async {
        closed = true
        let pending = timer.cancel()
        let active = activeFlush
        active?.cancel()
        dirtyDirectories.removeAll()
        await pending?.value
        await active?.value
        activeFlush = nil
    }
}
