import Synchronization
import SenseCore
import Darwin
import Foundation
import NativeAgentShared
import PersistenceCore
import os
// Blueprint: | `EventDeadlinePhysiology.swift` | Observe ordered file, store and deadline signals for the body and root |


protocol BodySignal: NotificationCenter.AsyncMessage where Subject == NSObject {}

protocol BodyRootMessage: NotificationCenter.AsyncMessage where Subject == NSURL {
    var root: URL { get }
}

extension BodyRootMessage {
    func post() {
        NotificationCenter.default.post(self, subject: root as NSURL)
    }
}

extension NotificationCenter {
    func invalidations<Message: AsyncMessage>(for type: Message.Type) -> AsyncStream<Void> where Message.Subject: AnyObject {
        AsyncStream { feed in
            let token = addObserver(for: type) { _ in feed.yield(()) }
            feed.onTermination = { _ in self.removeObserver(token) }
        }
    }
}

public enum EventDeadlinePhysiology {
    /// Suppress self-write echoes only while every path matches the loop's completed generation.
    /// Without a loop ID deliver all events; system clock notifications always bypass suppression.
    public static func storeAndFileEvents(
        paths: [URL],
        stores: Set<StoreChange.Store> = [],
        notifications: [Notification.Name] = [],
        loopId: String? = nil
    ) -> AsyncStream<Void> {
        let normalized = Set(paths.map(\.standardizedFileURL))
        if let loopId {
            PhysiologySelfWriteRegistry.shared.register(loopId: loopId, paths: Array(normalized))
        }
        let pair = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        // Evaluate suppression at delivery because delayed filesystem events must be compared with the consumer's current read.
        let deliver: @Sendable () -> Void = { [continuation = pair.continuation] in
            if let loopId, PhysiologySelfWriteRegistry.shared.isSelfWriteEcho(loopId: loopId) { return }
            continuation.yield(())
        }
        let watcher = FileChangeWatcher(paths: Array(normalized)) { _ in
            deliver()
        }
        let changes = StoreChangeBus.shared.changes()
        let busTask = Task {
            for await change in changes {
                guard !Task.isCancelled else { return }
                if stores.contains(change.store) || normalized.contains(change.path.standardizedFileURL) {
                    deliver()
                }
            }
        }
        let notificationTokens = ObservationNotifications(
            center: .default, names: notifications
        ) { [continuation = pair.continuation] in
            continuation.yield(())
        }
        pair.continuation.onTermination = { _ in
            watcher.cancel()
            busTask.cancel()
            notificationTokens.cancel()
        }
        return pair.stream
    }

    public typealias DirectoryFiles = @Sendable (URL) throws -> [URL]
    /// A file shared with unrelated state can supply the exact value the page reads; nil uses filesystem identity.
    public typealias FileReading = @Sendable (URL) throws -> JSONValue?

    /// Arm invalidations before the initial read so racing writes remain buffered.
    @MainActor
    public static func refreshOnChanges(
        paths: [URL],
        stores: Set<StoreChange.Store> = [],
        notifications: [Notification.Name] = [],
        debounceDelay: Duration = .milliseconds(250),
        directoryFiles: @escaping DirectoryFiles = { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) },
        label: String = "",
        notificationReceived: @escaping @Sendable (Notification.Name) -> Void = { _ in },
        notificationsArmed: @escaping @Sendable () -> Void = {},
        refresh: @escaping @MainActor @Sendable () async -> Void
    ) async {
        let observation = await readEvents(paths: paths, stores: stores, notifications: notifications,
            directoryFiles: directoryFiles, notificationReceived: notificationReceived, notificationsArmed: notificationsArmed)
        let causes = Mutex(Set<String>())
        let debouncer = StoreReloadDebouncer(delay: debounceDelay) {
            causes.withLock {
                if !label.isEmpty, !$0.isEmpty { nativeLog("[page] %@ refresh cause=%@", label, $0.sorted().joined(separator: ",")) }
                $0.removeAll()
            }
            await refresh()
        }
        // Arm before reading so a racing write remains buffered for replay.
        await refresh()
        guard !Task.isCancelled else {
            await debouncer.cancel()
            await observation.cancel()
            return
        }
        await debouncer.setVisible(true)

        for await cause in observation.stream {
            guard !Task.isCancelled else { break }
            _ = causes.withLock { $0.insert(cause) }
            await debouncer.signal()
        }
        await debouncer.cancel()
        await observation.cancel()
    }

    public struct ReadEvents: Sendable {
        public let stream: AsyncStream<String>
        public let cancel: @Sendable () async -> Void
    }

    @concurrent public static func readEvents(
        paths: [URL], stores: Set<StoreChange.Store> = [], notifications: [Notification.Name] = [],
        directoryFiles: @escaping DirectoryFiles = { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) },
        fileReading: @escaping FileReading = { _ in nil },
        notificationReceived: @escaping @Sendable (Notification.Name) -> Void = { _ in },
        notificationsArmed: @escaping @Sendable () -> Void = {}
    ) async -> ReadEvents {
        let normalized = Set(paths.map(\.standardizedFileURL))
        let pair = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let files = ReadFiles(paths: normalized, directoryFiles: directoryFiles, fileReading: fileReading, changed: pair.continuation)
        let changes = StoreChangeBus.shared.changes()
        let bus = Task {
            for await change in changes {
                guard !Task.isCancelled else { return }
                if stores.contains(change.store) { pair.continuation.yield("store:" + change.store.rawValue) }
                else if normalized.contains(change.path.standardizedFileURL) { await files.receive() }
            }
        }
        let tokens = notifications.map { name in
            ObservationNotifications(center: .default, names: [name]) {
                notificationReceived(name)
                pair.continuation.yield(name.rawValue)
            }
        }
        notificationsArmed()
        pair.continuation.onTermination = { _ in
            bus.cancel()
            tokens.forEach { $0.cancel() }
            Task { await files.cancel() }
        }
        await files.start()
        return ReadEvents(stream: pair.stream, cancel: {
            bus.cancel()
            tokens.forEach { $0.cancel() }
            await files.cancel()
            pair.continuation.finish()
        })
    }

    /// Directory metadata is not a page's input. Watch the owner's selected entries and traversal directories, including in-place edits.
    /// An unreadable identity cannot suppress its owner's read, which reports the source failure.
    private actor ReadFiles {
        private struct File: Equatable {
            let mode: mode_t
            let device: dev_t
            let inode: ino_t
            let size: off_t
            let modifiedSeconds: Int
            let modifiedNanoseconds: Int
        }
        private enum Identity: Equatable {
            case missing
            case file(File)
            case directory(device: dev_t, inode: ino_t)
            case value(JSONValue)
        }
        private let paths: Set<URL>
        private let directoryFiles: DirectoryFiles
        private let fileReading: FileReading
        private let changed: AsyncStream<String>.Continuation
        private var watcher: FileChangeWatcher?
        private var watched: Set<URL> = []
        private var previous: [URL: Identity]?
        private var stopped = false
        private let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        private var eventTask: Task<Void, Never>?

        init(paths: Set<URL>, directoryFiles: @escaping DirectoryFiles, fileReading: @escaping FileReading,
             changed: AsyncStream<String>.Continuation) {
            self.paths = paths; self.directoryFiles = directoryFiles; self.fileReading = fileReading; self.changed = changed
        }

        func start() {
            guard !stopped else { return }
            receive(initial: true)
            let stream = events.stream
            eventTask = Task { [weak self] in
                for await _ in stream {
                    guard !Task.isCancelled else { return }
                    await self?.receive()
                }
            }
        }

        func receive(initial: Bool = false) {
            guard !stopped else { return }
            var selected: Set<URL> = []
            var parents: [String: (resolved: String, isDirectory: Bool, linksLeft: Int)] = [:]
            do {
                try Self.subscriptions(paths, parents: &parents, into: &selected)
                if !selected.isSubset(of: watched) { arm(selected.union(watched)) }
                var current: [URL: Identity] = [:]
                for path in paths {
                    if let value = try fileReading(path) {
                        current[path] = .value(value)
                        continue
                    }
                    let identity = try Self.identity(path)
                    current[path] = identity
                    let readsDirectory: Bool
                    switch identity {
                    case .directory: readsDirectory = true
                    case .missing: readsDirectory = path.hasDirectoryPath
                    case .file, .value: readsDirectory = false
                    }
                    if readsDirectory {
                        for entry in try directoryFiles(path) {
                            current[entry.standardizedFileURL] = try Self.identity(entry)
                        }
                    }
                }
                let extra = Set(current.keys).subtracting(paths)
                if !extra.isEmpty {
                    try Self.subscriptions(extra, parents: &parents, into: &selected)
                }
                if selected != watched { arm(selected) }
                defer { previous = current }
                if !initial, current != previous { changed.yield("file") }
            } catch {
                // A chain that cannot be read keeps every watch already armed and adds the link parents seen so far, so a repair reaches its owner.
                if !selected.isSubset(of: watched) { arm(selected.union(watched)) }
                previous = nil
                changed.yield("file")
            }
        }

        private func arm(_ paths: Set<URL>) {
            let previous = watcher
            let pending = events.continuation
            watcher = FileChangeWatcher(paths: Array(paths), onFailure: { [weak self] _ in
                Task { await self?.failed() }
            }) { _ in
                pending.yield(())
            }
            watched = paths
            previous?.cancel()
        }

        private static func appendPath(_ base: String, component: String) -> String {
            base == "/" ? "/" + component : base + "/" + component
        }

        private static func parentPath(_ path: String) -> String {
            let parent = (path as NSString).deletingLastPathComponent
            return parent.isEmpty ? "/" : parent
        }

        private static func subscriptions(
            _ paths: Set<URL>,
            parents: inout [String: (resolved: String, isDirectory: Bool, linksLeft: Int)],
            into selected: inout Set<URL>
        ) throws {
            for path in paths {
                let standardized = path.standardizedFileURL.path
                let parent = parentPath(standardized)
                let start: (resolved: String, isDirectory: Bool, linksLeft: Int)
                if let known = parents[parent] {
                    start = known
                } else {
                    // The kernel's symlink traversal limit also bounds expanding cycles such as link -> link/child.
                    var linksLeft = Int(MAXSYMLINKS)
                    let parentComponents = parent.split(separator: "/").map(String.init)
                    let resolved = try walk(ArraySlice(parentComponents), from: "/", isDirectory: true, linksLeft: &linksLeft, into: &selected)
                    start = (resolved.path, resolved.isDirectory, linksLeft)
                    parents[parent] = start
                }
                var linksLeft = start.linksLeft
                let leaf = standardized == "/" ? "" : (standardized as NSString).lastPathComponent
                let resolved = leaf.isEmpty
                    ? (path: start.resolved, isDirectory: start.isDirectory)
                    : try walk([leaf], from: start.resolved, isDirectory: start.isDirectory, linksLeft: &linksLeft, into: &selected)
                selected.insert(URL(fileURLWithPath: resolved.path, isDirectory: resolved.isDirectory).standardizedFileURL)
            }
        }

        /// Resolve `components` from `start`, following links; every link's parent is watched, so a change to the link reaches its owner.
        private static func walk(_ components: ArraySlice<String>, from start: String, isDirectory startDirectory: Bool, linksLeft: inout Int,
                                 into selected: inout Set<URL>) throws -> (path: String, isDirectory: Bool) {
            var remaining = components
            var resolved = start
            var isDirectory = startDirectory
            while let component = remaining.first {
                remaining = remaining.dropFirst()
                if component == "." || component.isEmpty || component == "/" { continue }
                if component == ".." { resolved = parentPath(resolved); isDirectory = true; continue }
                let next = appendPath(resolved, component: component)
                var info = stat()
                if unsafe lstat(next, &info) != 0 {
                    let code = errno
                    if code == ENOENT { resolved = next; isDirectory = false; continue }
                    selected.insert(URL(fileURLWithPath: resolved, isDirectory: isDirectory))
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
                }
                if info.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK) {
                    selected.insert(URL(fileURLWithPath: resolved, isDirectory: isDirectory))
                    guard linksLeft > 0 else { throw POSIXError(.ELOOP) }
                    linksLeft -= 1
                    let target = try FileManager.default.destinationOfSymbolicLink(atPath: next)
                    if target.hasPrefix("/") { resolved = "/"; isDirectory = true }
                    remaining = ArraySlice(target.split(separator: "/").map(String.init) + Array(remaining))
                } else {
                    resolved = next
                    isDirectory = info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
                }
            }
            return (resolved, isDirectory)
        }

        private func failed() {
            guard !stopped else { return }
            previous = nil
            changed.yield("file")
        }

        func cancel() {
            stopped = true
            events.continuation.finish()
            eventTask?.cancel()
            eventTask = nil
            watcher?.cancel()
            watcher = nil
        }

        private static func identity(_ url: URL) throws -> Identity {
            var info = stat()
            if stat(url.path, &info) != 0 {
                let code = errno
                if code == ENOENT { return .missing }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
            if info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) {
                return .directory(device: info.st_dev, inode: info.st_ino)
            }
            return .file(File(
                mode: info.st_mode & mode_t(S_IFMT),
                device: info.st_dev,
                inode: info.st_ino,
                size: info.st_size,
                modifiedSeconds: info.st_mtimespec.tv_sec,
                modifiedNanoseconds: info.st_mtimespec.tv_nsec
            ))
        }
    }
}
