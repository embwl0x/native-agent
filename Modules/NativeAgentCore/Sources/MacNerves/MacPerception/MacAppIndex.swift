import CoreFoundation
import Dispatch
import Foundation
import Synchronization
import AppKit
import CoreServices
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MacAppIndex.swift` | Every app on the Mac, kept with its folders; an update reads only the bundles Spotlight names and the other copies of the same app; an app that carries an MCP switch or tool of its own says where when it is asked; first reads await gather, failure or shutdown |

public final class MacAppIndex: @unchecked Sendable {
    public static let shared = MacAppIndex()

    public struct App: @unchecked Sendable {
        public let url: URL
        public let info: NSDictionary?
        public let name: String
        public let bundleID: String?
        public let version: String
        public let platform: String
        public let kind: String
        public let classificationFailures: [String]
        public var agentDoor: String? { MacAppIndex.agentDoor(url) }
        public var installationUncertain: Bool {
            kind != "copy" && platform != "ios" && kind == "unavailable"
        }
        public var scriptable: Bool? { info.map { $0["OSAScriptingDefinition"] is String } }
    }

    public struct Inventory: Sendable {
        public let apps: [App]
        public let directoryGaps: [String]
    }

    public static func collisions(_ apps: [App]) -> Set<String> {
        var seen: Set<String> = [], twice: Set<String> = []
        for app in apps where !seen.insert(app.name.lowercased()).inserted { twice.insert(app.name.lowercased()) }
        return twice
    }

    static let appFolders: [String] = ["/Applications", "/System/Applications",
        FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.appendingPathComponent("Applications").path]

    static let buildFolders: Set<String> = ["DerivedData", "dist", "build", "Build", "target", "node_modules", ".build", "out", "Products", "__pycache__",
        "release-builds"]

    public static func installed(_ apps: [App]) -> [App] { apps.filter { $0.kind == "installed" && $0.platform == "mac" } }

    private let queue = DispatchQueue(label: "NativeAgent.MacAppIndex", qos: .utility)
    private var query: MDQuery?
    private var failure: Error?
    private struct Folder {
        let excluded: Bool
        let workingTree: Bool
        let gaps: [String]
    }
    private struct Found {
        let parent: URL?
        let app: App?
    }
    private var found: [MDItem: Found] = [:]
    private var folders: [URL: Folder] = [:]
    private var rows: [App] = []
    private var directoryGaps: [String] = []
    private let snapshot = Mutex<Result<Inventory, Error>?>(nil)
    private var observers: [NSObjectProtocol] = []
    private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var gathering = true
    private var stopped = false
    private var gatherWaiters: [UUID: ContinuationOnce<Result<Void, Error>>] = [:]

    private init() {
        queue.async { [self] in
            query = MDQueryCreate(nil, "kMDItemContentTypeTree == 'com.apple.application-bundle'" as CFString, nil, nil)
            guard let query else { return failedToStart() }
            MDQuerySetSearchScope(query, [kMDQueryScopeComputer] as CFArray, 0)
            MDQuerySetDispatchQueue(query, queue)
            for name in [kMDQueryDidFinishNotification, kMDQueryDidUpdateNotification].compactMap({ $0 }) {
                observers.append(NotificationCenter.default.addObserver(forName: Notification.Name(name as String), object: query,
                    queue: nil) { [self] notification in
                    guard !stopped, failure == nil, let query = self.query else { return }
                    let gathered = notification.name.rawValue == kMDQueryDidFinishNotification as String
                    let changed = bringForward(query, named: gathered ? nil : Self.named(in: notification))
                    if gathered { finishGather() }
                    if changed { for continuation in listeners.values { continuation.yield(()) } }
                })
            }
            if !MDQueryExecute(query, CFOptionFlags(kMDQueryWantsUpdates.rawValue)) { failedToStart() }
        }
    }

    private func failedToStart() {
        let cause = MacControlError.ioFailure("The Mac's app index could not start. Check Spotlight indexing in System Settings → Spotlight, then try again.")
        failure = cause
        snapshot.withLock { $0 = .failure(cause) }
        stopQuery()
        finishGather()
    }

    private func finishGather() {
        guard gathering else { return }
        gathering = false
        if failure == nil { snapshot.withLock { $0 = .success(Inventory(apps: rows, directoryGaps: directoryGaps)) } }
        let pending = Array(gatherWaiters.values)
        gatherWaiters.removeAll()
        for waiter in pending {
            if let failure { waiter.resume(.failure(failure)) }
            else { waiter.resume(.success(())) }
        }
    }

    private func initialGather(context: MacOperationContext) async throws {
        try Task.checkCancellation()
        if let snapshot = self.snapshot.withLock({ $0 }) {
            _ = try snapshot.get()
            return
        }
        let id = UUID()
        let answer = ContinuationOnce<Result<Void, Error>>()
        queue.async { [self] in
            guard answer.isPending else { return }
            if gathering { gatherWaiters[id] = answer }
            else if let failure { answer.resume(.failure(failure)) }
            else { answer.resume(.success(())) }
        }
        defer { queue.async { self.gatherWaiters[id] = nil } }
        try await answer.wait(budget: context.waitBudget, cancellingWith: .failure(context.cancellationError), onCancel: { [self] in
            queue.async { self.gatherWaiters[id] = nil }
        }).get()
        try Task.checkCancellation()
    }

    private func stopQuery() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        if let query { MDQueryStop(query) }
        query = nil
    }

    public func shutdown() async {
        await withCheckedContinuation { done in
            queue.async { [self] in
                stopped = true
                let cause = failure ?? CancellationError()
                failure = cause
                stopQuery()
                finishGather()
                listeners.values.forEach { $0.finish() }
                listeners.removeAll()
                found.removeAll()
                folders.removeAll()
                rows.removeAll()
                directoryGaps.removeAll()
                snapshot.withLock { $0 = .failure(cause) }
                nativeLog("MacAppIndex: shutdown complete; query and listeners retired")
                done.resume()
            }
        }
    }

    public func changes(context: MacOperationContext) async throws -> AsyncStream<Void> {
        try await initialGather(context: context)
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [self] _ in queue.async { self.listeners[id] = nil } }
        do {
            return try await withTaskCancellationHandler(operation: { () async throws -> AsyncStream<Void> in
                try Task.checkCancellation()
                let answer: AsyncStream<Void> = try await withCheckedThrowingContinuation { (result: CheckedContinuation<AsyncStream<Void>, Error>) in
                    queue.async { [self] in
                        if let failure { return result.resume(throwing: failure) }
                        guard case .enqueued = continuation.yield(()) else {
                            result.resume(throwing: CancellationError()); return
                        }
                        listeners[id] = continuation
                        result.resume(returning: stream)
                    }
                }
                try Task.checkCancellation()
                return answer
            }, onCancel: { continuation.finish() })
        } catch {
            continuation.finish()
            throw error
        }
    }

    public func apps(context: MacOperationContext) async throws -> [App] {
        try await inventory(context: context).apps
    }

    public func inventory(context: MacOperationContext) async throws -> Inventory {
        try await initialGather(context: context)
        try Task.checkCancellation()
        return try checkedSnapshot()
    }

    public func readyApps() -> [App]? {
        snapshot.withLock { snapshot in
            if case .success(let inventory)? = snapshot { return inventory.apps }
            return nil
        }
    }

    public func apps() throws -> [App] {
        try checkedSnapshot().apps
    }

    private func checkedSnapshot() throws -> Inventory {
        try snapshot.withLock { snapshot in
            guard let snapshot else {
                throw MacControlError.ioFailure("""
                    app_index_not_ready: Spotlight has not finished gathering apps; no installed-app verdict is available. Try again after gathering \
                    completes.
                    """)
            }
            return try snapshot.get()
        }
    }

    private static func items(_ key: CFString?, in notification: Notification) -> [MDItem]? {
        guard let key, let list = notification.userInfo?[key as String] as? NSArray else { return nil }
        return (0..<list.count).map {
            unsafe Unmanaged<MDItem>.fromOpaque(CFArrayGetValueAtIndex(list as CFArray, $0)).takeUnretainedValue()
        }
    }

    private static func named(in notification: Notification) -> [MDItem]? {
        let added = items(kMDQueryUpdateAddedItems, in: notification)
        let changed = items(kMDQueryUpdateChangedItems, in: notification)
        let removed = items(kMDQueryUpdateRemovedItems, in: notification)
        guard added != nil || changed != nil || removed != nil else { return nil }
        return (added ?? []) + (changed ?? [])
    }

    private func bringForward(_ query: MDQuery, named: [MDItem]?) -> Bool {
        MDQueryDisableUpdates(query)
        defer { MDQueryEnableUpdates(query) }
        let results = Set((0..<MDQueryGetResultCount(query)).map {
            unsafe Unmanaged<MDItem>.fromOpaque(MDQueryGetResultAtIndex(query, $0)).takeUnretainedValue()
        })
        if named == nil { folders.removeAll() }
        var touched = named.map { results.subtracting(found.keys).union(results.intersection($0)) } ?? results
        let gone = found.keys.filter { !results.contains($0) }
        guard !touched.isEmpty || !gone.isEmpty else { return false }
        for item in touched { if let parent = found[item]?.parent { forget(parent) } }
        var before: [App] = [], after: [App] = []
        for item in gone {
            if let app = found.removeValue(forKey: item)?.app { before.append(app) }
        }
        func readAgain(_ items: Set<MDItem>) {
            for item in items {
                if let app = found[item]?.app { before.append(app) }
                let next = read(item)
                found[item] = next
                if let app = next.app { after.append(app) }
            }
        }
        readAgain(touched)
        let bundleIDs = Set((before + after).compactMap(\.bundleID))
        let copies = Set(found.compactMap { item, held in
            held.app?.bundleID.map(bundleIDs.contains) == true && !touched.contains(item) ? item : nil
        })
        readAgain(copies)
        touched.formUnion(copies)

        func identity(_ app: App) -> [String] {
            [app.bundleID ?? "", app.version, app.url.path, app.name, app.platform, app.kind] + app.classificationFailures
        }
        let gaps = keepStandingFolders()
        let moved = Set(before.map(identity)) != Set(after.map(identity))
        let changed = moved || gaps != directoryGaps
        if moved {
            rows = found.values.compactMap(\.app)
                .sorted { ($0.name.localizedLowercase, $0.url.path) < ($1.name.localizedLowercase, $1.url.path) }
        } else {
            let fresh = Dictionary(after.map { ($0.url.path, $0) }, uniquingKeysWith: { _, last in last })
            rows = rows.map { fresh[$0.url.path] ?? $0 }
        }
        directoryGaps = gaps
        if !gathering { snapshot.withLock { $0 = .success(Inventory(apps: rows, directoryGaps: gaps)) } }
        nativeLog("MacAppIndex: %ld apps, %ld bundles read, changed=%@", rows.count, touched.count, changed ? "true" : "false")
        return changed
    }

    private func forget(_ folder: URL) {
        var folder = folder
        while folder.path != "/" {
            folders[folder] = nil
            folder.deleteLastPathComponent()
        }
    }

    private func keepStandingFolders() -> [String] {
        var standing: Set<URL> = []
        for parent in Set(found.values.compactMap(\.parent)) {
            _ = classify(parent)
            var folder = parent
            while folder.path != "/", standing.insert(folder).inserted { folder.deleteLastPathComponent() }
        }
        folders = folders.filter { standing.contains($0.key) }
        return folders.values.flatMap(\.gaps).sorted()
    }

    private func classify(_ parent: URL) -> Folder {
        guard parent.path != "/" else { return Folder(excluded: false, workingTree: false, gaps: []) }
        if let folder = folders[parent] { return folder }
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let above = classify(parent.deletingLastPathComponent())
        var gaps: [String] = []
        var excluded = above.excluded || parent.lastPathComponent == "Library"
        if !excluded {
            do {
                let values = try parent.resourceValues(forKeys: [.isPackageKey])
                if let package = values.isPackage { excluded = package }
                else { gaps.append("\(parent.path): package classification unavailable") }
            } catch { gaps.append("\(parent.path): \(error.localizedDescription)") }
        }
        var workingTree = !excluded && parent.standardizedFileURL.path != home && (above.workingTree
            || FileManager.default.fileExists(atPath: parent.appendingPathComponent(".git").path)
            || FileManager.default.fileExists(atPath: parent.appendingPathComponent("Package.swift").path))
        if !excluded, !workingTree, parent.standardizedFileURL.path != home {
            do { workingTree = try FileManager.default.contentsOfDirectory(atPath: parent.path).contains { $0.hasSuffix(".xcodeproj") } }
            catch { gaps.append("\(parent.path): working-tree classification unavailable: \(error.localizedDescription)") }
        }
        let folder = Folder(excluded: excluded, workingTree: workingTree, gaps: gaps)
        folders[parent] = folder
        return folder
    }

    private func read(_ item: MDItem) -> Found {
        guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { return Found(parent: nil, app: nil) }
        let url = URL(fileURLWithPath: path)
        guard url.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { return Found(parent: nil, app: nil) }
        let parent = url.deletingLastPathComponent()
        let ancestors = classify(parent)
        guard !ancestors.excluded else { return Found(parent: parent, app: nil) }
        return Found(parent: parent, app: Self.application(at: url, item: item, workingTree: ancestors.workingTree))
    }

    func apps(checkingName query: String) throws -> [App] {
        var apps = try self.apps()
        let name = query.hasSuffix(".app") ? String(query.dropLast(4)) : query
        guard !name.isEmpty, !name.contains("/"), !name.contains("\0") else { return apps }
        for folder in Self.appFolders {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".app")
            guard FileManager.default.fileExists(atPath: url.path),
                  !apps.contains(where: { $0.url.path.caseInsensitiveCompare(url.path) == .orderedSame }) else { continue }
            apps.append(Self.application(at: url, item: nil, workingTree: false))
        }
        return apps
    }

    private static func application(at url: URL, item: MDItem?, workingTree: Bool) -> App {
        let path = url.path
        func attribute(_ key: CFString) -> String? {
            item.flatMap { MDItemCopyAttribute($0, key) as? String }
        }
        var failures: [String] = []
        let info = CFBundleCopyInfoDictionaryInDirectory(url as CFURL) as NSDictionary?
        if info == nil { failures.append("\(path): bundle information dictionary unavailable") }
        let identifier = info?["CFBundleIdentifier"] as? String ?? attribute(kMDItemCFBundleIdentifier)
        let bundleID = identifier.flatMap { $0.isEmpty ? nil : $0 }
        if bundleID == nil { failures.append("\(path): bundle identifier unavailable in bundle and Spotlight metadata") }
        let platforms: [String]
        if let supported = info?["CFBundleSupportedPlatforms"] as? [String], !supported.isEmpty {
            platforms = supported.map { $0.lowercased() }
        } else if let builtFor = info?["DTPlatformName"] as? String, !builtFor.isEmpty {
            platforms = [builtFor.lowercased()]
        } else { platforms = [] }
        let platform = !platforms.contains("macosx")
            && platforms.contains(where: { $0.hasPrefix("iphone") || $0.hasPrefix("ipad") || $0.hasPrefix("ios") }) ? "ios" : "mac"
        let buildOutput = url.pathComponents.contains { Self.buildFolders.contains($0) } || workingTree
        let inAppFolder = Self.appFolders.contains { NativeAgentWorkspaceRoot.relativePath(url.standardizedFileURL.path, under: $0)?.isEmpty == false }
        let kind: String
        if let bundleID, failures.isEmpty {
            if buildOutput { kind = "copy" }
            else if inAppFolder { kind = "installed" }
            else if let preferred = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID).first {
                kind = preferred.standardizedFileURL.path == url.standardizedFileURL.path ? "installed" : "copy"
            } else {
                kind = "unavailable"
                failures.append("\(path): Launch Services returned no preferred application for \(bundleID) outside the app folders")
            }
        } else {
            kind = "unavailable"
        }
        return App(url: url, info: info,
            name: attribute(kMDItemDisplayName) ?? url.deletingPathExtension().lastPathComponent,
            bundleID: bundleID,
            version: info?["CFBundleShortVersionString"] as? String ?? info?["CFBundleVersion"] as? String ?? attribute(kMDItemVersion) ?? "",
            platform: platform, kind: kind, classificationFailures: failures)
    }

    private static func agentDoor(_ app: URL) -> String? {
        let contents = app.appendingPathComponent("Contents")
        func names(_ place: String) -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: contents.appendingPathComponent(place).path)) ?? []
        }
        let frameworks = names("Frameworks").filter { $0.hasSuffix(".framework") }.sorted().map { "Frameworks/\($0)/Resources/en.lproj" }
        for place in ["MacOS", "Helpers", "Developer/usr/bin", "Resources", "Resources/en.lproj"] + frameworks {
            if let own = names(place).sorted().first(where: { $0.lowercased().hasPrefix("mcp") }) { return "Contents/\(place)/\(own)" }
        }
        return nil
    }
}
