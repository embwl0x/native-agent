import Synchronization
import Darwin
import Dispatch
import Foundation

// Blueprint: | `FileChangeWatcher.swift` | `FileChangeWatcher`, `Entry`; Shared vnode, independent cancellation. |

package final class ObservationNotifications: Sendable {
    private let center: NotificationCenter
    private let tokens: Mutex<[NSObjectProtocol]?>

    package init(center: NotificationCenter = .default, names: [Notification.Name],
                 accept: (@Sendable (Notification) -> Bool)? = nil,
                 invalidate: @escaping @Sendable () -> Void) {
        self.center = center
        tokens = Mutex(names.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { notification in
                if accept?(notification) ?? true { invalidate() }
            }
        })
    }

    package func cancel() {
        let retired = tokens.withLock { $0.take() }
        retired?.forEach(center.removeObserver)
    }

    deinit { cancel() }
}

public final class FileChangeWatcher: Sendable {
    public typealias ChangedPathSink = @Sendable (URL) -> Void
    public typealias FileEventSink = @Sendable (URL, DispatchSource.FileSystemEvent) -> Void
    fileprivate typealias Delivery = @Sendable (URL, DispatchSource.FileSystemEvent) -> @Sendable () -> Void
    package struct ArmingFailure: LocalizedError, Sendable {
        let path: URL
        let code: Int32

        public var errorDescription: String? {
            "Could not watch \(path.path): \(VerifiedPath.Failure.posix(code).message) (errno \(code))."
        }
    }
    private let id = UUID()
    private let paths: [URL]
    private let noFollow: Bool
    private let cancelled = Atomic(false)

    public convenience init(paths: [URL], onFailure: ChangedPathSink? = nil, handler: @escaping ChangedPathSink) {
        self.init(paths: paths, onFailure: onFailure, eventHandler: { path, _ in handler(path) })
    }

    public convenience init(paths: [URL], onFailure: ChangedPathSink? = nil, eventHandler: @escaping FileEventSink) {
        let report: (@Sendable (ArmingFailure) -> Void)? = onFailure.map { callback in
            { @Sendable failure in callback(failure.path) }
        }
        self.init(paths: paths, onFailure: report, delivery: { path, flags in
            let raw = flags.rawValue
            return { eventHandler(path, DispatchSource.FileSystemEvent(rawValue: raw)) }
        })
    }

    package convenience init(paths: [URL], observing root: URL?, noFollow: Bool, onFailure: @escaping @Sendable (ArmingFailure) -> Void,
                             observed: @escaping @Sendable (URL, PhysiologySelfWriteRegistry.Observation?) -> Void) {
        self.init(paths: paths, noFollow: noFollow, onFailure: onFailure, delivery: { path, _ in
            let observation = root.map { PhysiologySelfWriteRegistry.shared.observe($0, noFollow: noFollow) }
            return { observed(path, observation) }
        })
    }

    private init(paths: [URL], noFollow: Bool = false, onFailure: (@Sendable (ArmingFailure) -> Void)?, delivery: @escaping Delivery) {
        self.paths = Array(Set(paths.map(\.standardizedFileURL)))
        self.noFollow = noFollow
        SharedFileChangeWatcherRegistry.shared.subscribe(id: id, paths: self.paths, noFollow: noFollow, onFailure: onFailure, handler: delivery)
    }

    public var unarmedPaths: [URL] {
        return cancelled.load(ordering: .acquiring) ? paths : SharedFileChangeWatcherRegistry.shared.unarmedPaths(id: id, paths: paths, noFollow: noFollow)
    }

    public var isArmed: Bool { !paths.isEmpty && unarmedPaths.isEmpty }

    package var armingFailure: ArmingFailure? {
        SharedFileChangeWatcherRegistry.shared.armingFailure(id: id, paths: paths, noFollow: noFollow)
    }

    package func retryArming() {
        let unarmed = unarmedPaths
        guard !unarmed.isEmpty else { return }
        SharedFileChangeWatcherRegistry.shared.retryArming(id: id, paths: unarmed, noFollow: noFollow)
    }

    public static func armed(paths: [URL], handler: @escaping ChangedPathSink) async -> FileChangeWatcher {
        await Task.detached(priority: .utility) { FileChangeWatcher(paths: paths, handler: handler) }.value
    }

    public func cancel() {
        guard !cancelled.exchange(true, ordering: .acquiringAndReleasing) else { return }
        SharedFileChangeWatcherRegistry.shared.remove(id: id, paths: paths, noFollow: noFollow)
    }

    deinit { cancel() }
}

private final class SharedFileChangeWatcherRegistry: Sendable {
    static let shared = SharedFileChangeWatcherRegistry()

    private struct Key: Hashable, Sendable {
        let path: URL
        let noFollow: Bool
    }

    private final class Entry: @unchecked Sendable {
        struct Callbacks {
            let change: FileChangeWatcher.Delivery
            let failure: (@Sendable (FileChangeWatcher.ArmingFailure) -> Void)?
        }
        var handlers: [UUID: Callbacks]
        let armed = DispatchGroup()
        private let key: Key
        private var path: URL { key.path }
        private weak var registry: SharedFileChangeWatcherRegistry?
        private let queue = DispatchQueue(label: "com.nativeagent.persistence.file-watcher", qos: .utility)
        private let stateLock = NSCondition()
        private var source: DispatchSourceFileSystemObject?
        private var failureCode: Int32?
        private var armingDepth = 0
        private var stopped = false

        init(key: Key, registry: SharedFileChangeWatcherRegistry, id: UUID,
             onFailure: (@Sendable (FileChangeWatcher.ArmingFailure) -> Void)?, handler: @escaping FileChangeWatcher.Delivery) {
            self.key = key
            self.registry = registry
            handlers = [id: Callbacks(change: handler, failure: onFailure)]
            armed.enter()
        }

        func start() { queue.sync { arm() } }

        func retryArming() {
            queue.sync {
                guard !isArmed else { return }
                arm()
                if isArmed, let deliver = registry?.delivery(key, flags: .write) {
                    deliver()
                }
            }
        }

        var isArmed: Bool { armingFailure == nil }

        var armingFailure: FileChangeWatcher.ArmingFailure? {
            stateLock.lock()
            defer { stateLock.unlock() }
            while !stopped && armingDepth > 0 { stateLock.wait() }
            guard !stopped, source != nil else {
                return .init(path: path, code: stopped ? ECANCELED : failureCode ?? EIO)
            }
            return nil
        }

        func cancel() {
            stateLock.lock()
            guard !stopped else { stateLock.unlock(); return }
            stopped = true
            let old = source
            source = nil
            stateLock.broadcast()
            stateLock.unlock()
            old?.cancel()
        }

        deinit { cancel() }

        private var isStopped: Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return stopped
        }

        private func openEventPath(_ url: URL, flags: Int32) -> (fd: Int32, error: Int32) {
            guard key.noFollow else {
                let fd = open(url.path, flags)
                return (fd, fd < 0 ? errno : 0)
            }
            do { return (try VerifiedPath.open(url, flags: flags | O_NONBLOCK, preservingNotDirectory: true), 0) }
            catch VerifiedPath.Failure.notFound { return (-1, ENOENT) }
            catch VerifiedPath.Failure.symlinkComponent { return (-1, ELOOP) }
            catch VerifiedPath.Failure.posix(let code) { return (-1, code) }
            catch { return (-1, EIO) }
        }

        private func targetExists(_ url: URL) -> Bool {
            guard key.noFollow else { return FileManager.default.fileExists(atPath: url.path) }
            let target = openEventPath(url, flags: O_EVTONLY)
            guard target.fd >= 0 else { return false }
            close(target.fd)
            return true
        }

        private func arm(recheck: Bool = true) {
            stateLock.lock()
            guard !stopped else { stateLock.unlock(); return }
            armingDepth += 1
            let previous = source
            source = nil
            failureCode = nil
            stateLock.unlock()
            var failure: FileChangeWatcher.ArmingFailure?
            defer {
                stateLock.lock()
                armingDepth -= 1
                if let failure { failureCode = failure.code }
                let failed = armingDepth == 0 && !stopped && source == nil ? failureCode : nil
                stateLock.broadcast()
                stateLock.unlock()
                if let failed { registry?.publishFailure(key, entry: self, failure: .init(path: path, code: failed)) }
            }
            previous?.cancel()
            let (fd, targetFailure) = openEventPath(path, flags: O_EVTONLY)
            if fd >= 0 {
                install(fd: fd, directory: false, mask: [.write, .extend, .rename, .delete, .revoke, .attrib, .link])
                return
            }
            let missing = targetFailure == ENOENT
            guard !key.noFollow || missing || targetFailure == ELOOP else {
                failure = .init(path: path, code: targetFailure)
                return
            }
            var parent = path.deletingLastPathComponent()
            var child = path
            var (parentFD, parentFailure) = openEventPath(parent, flags: O_EVTONLY | O_DIRECTORY)
            while parentFD < 0, parentFailure == ENOENT || (key.noFollow && parentFailure == ELOOP) {
                let ancestor = parent.deletingLastPathComponent()
                guard ancestor != parent else {
                    failure = .init(path: path, code: parentFailure)
                    return
                }
                child = parent
                parent = ancestor
                (parentFD, parentFailure) = openEventPath(parent, flags: O_EVTONLY | O_DIRECTORY)
            }
            guard parentFD >= 0 else {
                failure = .init(path: path, code: parentFailure)
                return
            }
            install(fd: parentFD, directory: true, mask: [.write, .rename, .delete, .revoke])
            if recheck, missing, targetExists(child) {
                arm(recheck: false)
                if targetExists(path) {
                    let deliver = registry?.delivery(key, flags: .write)
                    queue.async { [self] in if !isStopped { deliver?() } }
                }
            }
        }

        private func install(fd: Int32, directory: Bool, mask: DispatchSource.FileSystemEvent) {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: queue)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source, !self.isStopped else { return }
                let event = source.data
                let deliver = self.registry?.delivery(self.key, flags: directory ? .write : event)
                if directory {
                    self.arm()
                    if self.targetExists(self.path) {
                        deliver?()
                    }
                } else {
                    if event.contains(.rename) || event.contains(.delete) || event.contains(.revoke) {
                        self.arm()
                    }
                    deliver?()
                }
            }
            stateLock.lock()
            guard !stopped else {
                stateLock.unlock()
                source.resume()
                source.cancel()
                return
            }
            let previous = self.source
            self.source = source
            stateLock.unlock()
            previous?.cancel()
            source.resume()
        }
    }

    private let entries = Mutex<[Key: Entry]>([:])

    func subscribe(id: UUID, paths: [URL], noFollow: Bool, onFailure: (@Sendable (FileChangeWatcher.ArmingFailure) -> Void)?,
                   handler: @escaping FileChangeWatcher.Delivery) {
        for path in paths {
            add(id: id, key: Key(path: path, noFollow: noFollow), onFailure: onFailure, handler: handler)
        }
    }

    private func add(id: UUID, key: Key, onFailure: (@Sendable (FileChangeWatcher.ArmingFailure) -> Void)?,
                     handler: @escaping FileChangeWatcher.Delivery) {
        let (entry, start) = entries.withLock { entries in
            if let entry = entries[key] {
                entry.handlers[id] = Entry.Callbacks(change: handler, failure: onFailure)
                return (entry, false)
            }
            let entry = Entry(key: key, registry: self, id: id, onFailure: onFailure, handler: handler)
            entries[key] = entry
            return (entry, true)
        }
        guard start else {
            entry.armed.wait()
            if let onFailure, let failure = entry.armingFailure { onFailure(failure) }
            return
        }
        defer { entry.armed.leave() }
        entry.start()
    }

    private func delivery(_ key: Key, flags: DispatchSource.FileSystemEvent) -> @Sendable () -> Void {
        let handlers = entries.withLock { $0[key]?.handlers.values.map(\.change) ?? [] }
        let deliveries = handlers.map { $0(key.path, flags) }
        return { for deliver in deliveries { deliver() } }
    }

    private func publishFailure(_ key: Key, entry: Entry, failure: FileChangeWatcher.ArmingFailure) {
        let handlers = entries.withLock { entries -> [@Sendable (FileChangeWatcher.ArmingFailure) -> Void] in
            guard entries[key] === entry else { return [] }
            return entry.handlers.values.compactMap(\.failure)
        }
        for handler in handlers { handler(failure) }
    }

    func unarmedPaths(id: UUID, paths: [URL], noFollow: Bool) -> [URL] {
        let observations = subscriptions(id: id, paths: paths, noFollow: noFollow)
        return zip(paths, observations).compactMap { path, entry in
            entry?.isArmed == true ? nil : path
        }
    }

    func retryArming(id: UUID, paths: [URL], noFollow: Bool) {
        for case let entry? in subscriptions(id: id, paths: paths, noFollow: noFollow) { entry.retryArming() }
    }

    func armingFailure(id: UUID, paths: [URL], noFollow: Bool) -> FileChangeWatcher.ArmingFailure? {
        subscriptions(id: id, paths: paths, noFollow: noFollow).lazy.compactMap { $0?.armingFailure }.first
    }

    private func subscriptions(id: UUID, paths: [URL], noFollow: Bool) -> [Entry?] {
        entries.withLock { entries in
            paths.map { path -> Entry? in
                guard let entry = entries[Key(path: path, noFollow: noFollow)], entry.handlers[id] != nil else { return nil }
                return entry
            }
        }
    }

    func remove(id: UUID, paths: [URL], noFollow: Bool) {
        var retired: [Entry] = []
        entries.withLock { entries in
            for path in paths {
                let key = Key(path: path, noFollow: noFollow)
                guard let entry = entries[key] else { continue }
                entry.handlers.removeValue(forKey: id)
                if entry.handlers.isEmpty {
                    entries.removeValue(forKey: key)
                    retired.append(entry)
                }
            }
        }
        retired.forEach { $0.cancel() }
    }
}
