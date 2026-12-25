import AppKit
import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `MacApplications.swift` | Checked Mac application launch, activation, quit and installed app lookup |

public final class MacApplications: Sendable {
    public init() {}

    package static var defaultBrowser: String? {
        guard let web = URL(string: "https://example.invalid"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: web) else { return nil }
        return app.deletingPathExtension().lastPathComponent
    }

    public func focusApp(named name: String, context: MacOperationContext) async throws -> AppControlRunResult {
        let query = normalizedAppQuery(name)
        guard !query.isEmpty else { throw MacControlError.missingField("app") }
        let indexedURL = await Self.indexedApplicationURL(named: query, context: context)
        return try await Self.openAppOnMain(named: query, front: true, indexedURL: indexedURL, context: context)
    }

    public func launchApp(named name: String, context: MacOperationContext) async throws -> AppControlRunResult {
        let query = normalizedAppQuery(name)
        guard !query.isEmpty else { throw MacControlError.missingField("app") }
        let indexedURL = await Self.indexedApplicationURL(named: query, context: context)
        return try await Self.openAppOnMain(named: query, front: false, indexedURL: indexedURL, context: context)
    }

    public func quitApp(named name: String, context: MacOperationContext) async throws -> AppControlRunResult {
        let query = normalizedAppQuery(name)
        guard !query.isEmpty else { throw MacControlError.missingField("app") }
        let indexedURL = await Self.indexedApplicationURL(named: query, context: context)
        return try await Self.quitAppOnMain(named: query, indexedURL: indexedURL, context: context)
    }

    public func isApplicationRunning(matching name: String, context: MacOperationContext) async throws -> Bool {
        let query = normalizedAppQuery(name)
        guard !query.isEmpty else { throw MacControlError.missingField("app") }
        let indexedURL = await Self.indexedApplicationURL(named: query, context: context)
        return try await Self.isApplicationRunningOnMain(matching: query, indexedURL: indexedURL)
    }

    private func normalizedAppQuery(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @MainActor
    private static func isApplicationRunningOnMain(matching query: String, indexedURL: Result<URL?, Error>) throws -> Bool {
        try !runningApplications(matching: query, indexedURL: indexedURL).isEmpty
    }

    @MainActor
    private static func openAppOnMain(named query: String, front: Bool, indexedURL: Result<URL?, Error>,
        context: MacOperationContext) async throws -> AppControlRunResult {
        try Task.checkCancellation()
        let running = try runningApp(matching: query, indexedURL: indexedURL)
        guard let url = try running?.bundleURL ?? indexedURL.get() else {
            throw ToolFailureError("app_not_found: \(query)", argumentPath: "name",
                accepted: "An installed app's exact name, bundle identifier or .app path.", effects: .none)
        }
        if let running, !front {
            return runResult(requested: query, app: running, launched: false, activated: false, terminated: false)
        }
        let held = try await openApplication(at: url, pid: running?.pid, activates: front, context: context)
        let app = held.value
        let frontmost = NSWorkspace.shared.frontmostApplication
        let activated = front && frontmost?.pid == app.pid
        if front && !activated {
            throw ToolFailureError("""
                Workspace opened \(url.path), but the frontmost app is \
                \(frontmost?.localizedName ?? "none") (pid: \(frontmost?.pid ?? 0)), not \(query) (pid: \(app.pid)).
                """,
                effects: .occurred, owner: "macOS application activation", tap: "Dock > \(app.localizedName ?? query)")
        }
        var result = runResult(requested: query, app: app, fallbackURL: url,
            launched: running == nil, activated: activated, terminated: false)
        result.observations = held.receipt
        return result
    }

    @MainActor
    static func activate(_ app: NSRunningApplication, context: MacOperationContext) async throws -> [String: JSONValue] {
        try Task.checkCancellation()
        let held = try await MacBodyNerve.holding(pid: app.pid, context: context, expect: .activateOrRaise) {
            guard context.driver?.allowsForeground(context: context) == true else {
                throw MacControlError.appControlFailed(MacAttentionSessionStore.driverRefusal(context: context))
            }
            guard app.activate() else {
                throw MacControlError.appControlFailed("macOS refused activation for pid \(app.pid).")
            }
            try await observeActivation(of: app.pid)
        }
        return held.receipt
    }

    @MainActor
    static func observeActivation(of pid: Int32) async throws {
        let collector = MacAXEffectCollector()
        let center = NSWorkspace.shared.notificationCenter
        let observers = activationObservations(pid: pid, center: center, collector: collector)
        defer { observers.forEach { center.removeObserver($0) } }
        let end = await macSettle("activation", signals: MacWaitSignals(collector: collector), patience: 3) {
            try Task.checkCancellation()
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
                throw MacControlError.appControlFailed("The app exited while waiting for macOS to activate pid \(pid).")
            }
            return NSWorkspace.shared.frontmostApplication?.pid == pid
        }
        try Task.checkCancellation()
        if case .failed(let error) = end { throw error }
    }

    private static func activationObservations(
        pid: Int32, center: NotificationCenter, collector: MacAXEffectCollector
    ) -> [NSObjectProtocol] {
        [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { notification in
                if (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.pid == pid {
                    collector.signal()
                }
            }
        }
    }

    @MainActor
    private static func quitAppOnMain(named query: String, indexedURL: Result<URL?, Error>, context: MacOperationContext) async throws -> AppControlRunResult {
        let running = try runningApplications(matching: query, indexedURL: indexedURL)
        guard let first = running.first else {
            if let url = try indexedURL.get() {
                return AppControlRunResult(
                    requestedName: query,
                    matchedName: url.deletingPathExtension().lastPathComponent,
                    bundleIdentifier: Bundle(url: url)?.bundleIdentifier,
                    processIdentifier: nil,
                    launched: false,
                    activated: false,
                    terminated: false,
                    alreadyInDesiredState: true
                )
            }
            throw MacControlError.appControlFailed("app_not_running_or_not_found: \(query)")
        }
        let identities = Set(running.map {
            $0.bundleURL?.standardizedFileURL.path ?? $0.bundleIdentifier ?? "pid:\($0.pid)"
        })
        guard identities.count == 1 else {
            throw MacControlError.appControlFailed("app_query_ambiguous: use an exact app name or bundle identifier")
        }
        for app in running {
            try await terminate(app, context: context)
        }
        return runResult(
            requested: query,
            app: first,
            launched: false,
            activated: false,
            terminated: true
        )
    }

    @MainActor
    private static func terminate(_ app: NSRunningApplication, context: MacOperationContext) async throws {
        try Task.checkCancellation()
        if app.isTerminated { return }
        let collector = MacAXEffectCollector()
        let signals = MacWaitSignals(collector: collector)
        let center = NSWorkspace.shared.notificationCenter
        let pid = app.pid
        let observer = terminationObservation(pid: pid, center: center, collector: collector)
        defer { center.removeObserver(observer); signals.stop() }
        if app.isTerminated { return }
        if let refusal = MacAppActGate.refusal(pid: pid, context: context) { throw refusal }
        guard context.driver?.allowsEmission(context: context) == true else {
            throw MacControlError.appControlFailed(MacAttentionSessionStore.driverRefusal(context: context))
        }
        guard app.terminate() else {
            throw MacControlError.appControlFailed("macOS refused the quit request for pid \(pid); inspect the app before requesting quit again.")
        }
        let end = await macSettle("quit", signals: signals, patience: 10) {
            app.isTerminated
        }
        try Task.checkCancellation()
        guard end.isHeld else {
            throw MacControlError.appControlFailed("""
                Quit was requested for pid \(pid), but the app is still running. It is likely waiting for a person at a save sheet, \
                or it declined to quit; inspect the app before requesting quit again.
                """)
        }
    }

    private static func terminationObservation(
        pid: Int32, center: NotificationCenter, collector: MacAXEffectCollector
    ) -> NSObjectProtocol {
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) { notification in
            if (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.pid == pid {
                collector.record(MacAXEffectNotification(kind: notification.name.rawValue, at: Date()))
            }
        }
    }

    @MainActor
    private static func openApplication(at url: URL, pid: pid_t?, activates: Bool, context: MacOperationContext) async throws
        -> (value: NSRunningApplication, receipt: [String: JSONValue]) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activates
        config.allowsRunningApplicationSubstitution = false
        return try await MacBodyNerve.holding(pid: pid, bundleURL: url, context: context,
                                             background: !activates, expect: .activateOrRaise) {
            try Task.checkCancellation()
            guard (activates ? context.driver?.allowsForeground(context: context)
                             : context.driver?.allowsBackgroundEmission(context: context)) == true else {
                throw ToolFailureError(MacAttentionSessionStore.driverRefusal(context: context), effects: .none,
                    owner: "Mac attention", tap: "NativeAgent Mac chat > composer controls > Let [agent name] use the Mac",
                    personDecides: true)
            }
            let budget = context.waitBudget.capped(seconds: Double(MacControl.operationTimeoutSeconds(action: "go", body: [:])))
            let completion = ContinuationOnce<(app: NSRunningApplication?, error: Error?)?>()
            NSWorkspace.shared.openApplication(at: url, configuration: config) { @Sendable app, error in
                completion.resume((app, error))
            }
            guard let reply = await completion.wait(budget: budget, cancellingWith: nil) else {
                try Task.checkCancellation()
                throw ToolFailureError("Workspace did not confirm opening \(url.path) before the deadline.", effects: .unknown,
                    owner: "macOS Launch Services", tap: "Finder > \(url.path) > Open", status: .timeout)
            }
            if let app = reply.app, reply.error == nil {
                context.driver?.noteDelivered(to: app.pid)
                if activates && !Task.isCancelled {
                    do { try await observeActivation(of: app.pid) }
                    catch is CancellationError {}
                }
                return app
            }
            let cause = reply.error.map { error in
                let error = error as NSError
                return "\(error.domain) (\(error.code)): \(error.localizedDescription)"
            } ?? "Workspace returned no application or error for \(url.path)."
            throw ToolFailureError(cause, effects: .unknown,
                owner: "macOS Launch Services", tap: "Finder > \(url.path) > Open")
        }
    }

    @MainActor
    private static func runningApp(matching query: String, indexedURL: Result<URL?, Error>) throws -> NSRunningApplication? {
        let running = try runningApplications(matching: query, indexedURL: indexedURL)
        let identities = Set(running.map {
            $0.bundleURL?.standardizedFileURL.path ?? $0.bundleIdentifier ?? "pid:\($0.pid)"
        })
        guard identities.count <= 1 else {
            let candidates = running.map { """
                \($0.localizedName ?? "unnamed") [\($0.bundleIdentifier ?? "no bundle id")] \($0.bundleURL?.path ?? "pid:\($0.pid)")
                """ }.sorted().joined(separator: "; ")
            throw ToolFailureError("app_query_ambiguous: \(query) matches \(candidates). Choose an exact app name, bundle identifier or .app path.",
                argumentPath: "name", accepted: candidates, effects: .none)
        }
        return running.first
    }

    @MainActor
    private static func runningApplications(matching query: String, indexedURL: Result<URL?, Error>) throws -> [NSRunningApplication] {
        let running = NSWorkspace.shared.runningApplications
        let lower = query.lowercased()
        func preferRegular(_ apps: [NSRunningApplication]) -> [NSRunningApplication] {
            let regular = apps.filter { $0.activationPolicy == .regular }
            return regular.isEmpty ? apps : regular
        }
        if query.contains("/") {
            let requested = URL(fileURLWithPath: NativeAgentWorkspaceRoot.fileSpelling(query))
                .resolvingSymlinksInPath().standardizedFileURL
            return running.filter { $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == requested }
        }
        let appName = query.lowercased().hasSuffix(".app") ? String(query.dropLast(4)) : query
        if looksLikeBundleIdentifier(query) {
            let exactBundle = running.filter { ($0.bundleIdentifier ?? "").caseInsensitiveCompare(query) == .orderedSame }
            if !exactBundle.isEmpty { return preferRegular(exactBundle) }
        }
        let indexed = try indexedURL.get()
        if let indexed,
           indexed.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(appName) == .orderedSame {
            return running.filter { $0.bundleURL?.standardizedFileURL == indexed.standardizedFileURL }
        }
        let exactFile = running.filter {
            $0.bundleURL?.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(appName) == .orderedSame
        }
        if !exactFile.isEmpty { return exactFile }
        let exactName = running.filter {
            ($0.localizedName ?? "").caseInsensitiveCompare(appName) == .orderedSame
        }
        if !exactName.isEmpty { return preferRegular(exactName) }
        let exactBundle = running.filter { ($0.bundleIdentifier ?? "").caseInsensitiveCompare(query) == .orderedSame }
        if !exactBundle.isEmpty { return preferRegular(exactBundle) }
        guard indexed == nil else { return [] }
        let partial = running.filter { app in
            let name = (app.localizedName ?? "").lowercased()
            let bundle = (app.bundleIdentifier ?? "").lowercased()
            return name.contains(lower) || bundle.contains(lower)
        }
        return preferRegular(partial)
    }

    public static func installedApplicationURL(named query: String) throws -> URL? {
        try installedApplicationURL(named: query, apps: { try MacAppIndex.shared.apps() })
    }

    static func versionURL(named query: String) throws -> URL? {
        try installedApplicationURL(named: query, apps: { try MacAppIndex.shared.apps(checkingName: query) })
    }

    @concurrent private static func indexedApplicationURL(named query: String, context: MacOperationContext) async -> Result<URL?, Error> {
        let runningExactly = await MainActor.run {
            NSWorkspace.shared.runningApplications.contains {
                return ($0.bundleIdentifier ?? "").caseInsensitiveCompare(query) == .orderedSame
                    || (query.contains("/") && $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL
                        == URL(fileURLWithPath: NativeAgentWorkspaceRoot.fileSpelling(query)).resolvingSymlinksInPath().standardizedFileURL)
            }
        }
        if runningExactly { return .success(nil) }
        return await installedApplicationURL(named: query, context: context)
    }

    @concurrent static func installedApplicationURL(named query: String, context: MacOperationContext) async -> Result<URL?, Error> {
        do {
            if let url = explicitApplicationURL(named: query) { return .success(url) }
            let apps = try await MacAppIndex.shared.apps(context: context)
            return .success(try installedApplicationURL(named: query, apps: { apps }))
        } catch let stop as CancellationError {
            return .failure(stop)
        } catch let late as OperationWaitBudget.Exceeded {
            return .failure(late)
        } catch {
            return .failure(ToolFailureError(error.localizedDescription, effects: .none,
                owner: "macOS Spotlight app index", tap: "System Settings > Spotlight"))
        }
    }

    static func explicitApplicationURL(named query: String) -> URL? {
        let expandedQuery = NativeAgentWorkspaceRoot.fileSpelling(query)
        if expandedQuery.hasPrefix("/"), expandedQuery.hasSuffix(".app") {
            let url = URL(fileURLWithPath: expandedQuery)
            if isApplicationBundle(url) { return url }
        }
        return nil
    }

    private static func installedApplicationURL(named query: String, apps readApps: () throws -> [MacAppIndex.App]) throws -> URL? {
        if let url = explicitApplicationURL(named: query) { return url }
        let name = query.hasSuffix(".app") ? String(query.dropLast(4)) : query
        let apps: [MacAppIndex.App]
        do { apps = try readApps() }
        catch {
            throw ToolFailureError(error.localizedDescription, effects: .none,
                owner: "macOS Spotlight app index", tap: "System Settings > Spotlight")
        }
        let unresolved = apps.filter {
            $0.installationUncertain && (
                $0.bundleID?.caseInsensitiveCompare(query) == .orderedSame
                || $0.url.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(name) == .orderedSame
                || $0.name.caseInsensitiveCompare(name) == .orderedSame)
        }
        guard unresolved.isEmpty else {
            throw ToolFailureError("app_classification_unavailable: " + unresolved.flatMap(\.classificationFailures).joined(separator: "; "),
                effects: .none, owner: "macOS Spotlight app index", tap: "System Settings > Spotlight")
        }
        let installed = MacAppIndex.installed(apps)
        let bundleMatches = installed.filter { $0.bundleID?.caseInsensitiveCompare(query) == .orderedSame }
        let fileMatches = installed.filter { $0.url.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }
        let displayMatches = installed.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        let matches = !bundleMatches.isEmpty ? bundleMatches : !fileMatches.isEmpty ? fileMatches : displayMatches
        guard matches.count <= 1 else {
            let candidates = matches.map { "\($0.name) [\($0.bundleID ?? "no bundle id")] \($0.url.path)" }.joined(separator: "; ")
            throw ToolFailureError("app_query_ambiguous: \(query) matches \(candidates). Choose an exact .app path.",
                argumentPath: "name", accepted: candidates, effects: .none)
        }
        return matches.first?.url
    }

    private static func looksLikeBundleIdentifier(_ query: String) -> Bool {
        query.contains(".") && !query.contains("/") && !query.contains(" ")
    }

    private static func isApplicationBundle(_ url: URL) -> Bool {
        url.pathExtension.caseInsensitiveCompare("app") == .orderedSame
            && FileManager.default.fileExists(atPath: url.path)
    }

    @MainActor
    private static func runResult(
        requested: String,
        app: NSRunningApplication,
        fallbackURL: URL? = nil,
        launched: Bool,
        activated: Bool,
        terminated: Bool
    ) -> AppControlRunResult {
        let name = app.localizedName ?? fallbackURL?.deletingPathExtension().lastPathComponent
        let bundleIdentifier = app.bundleIdentifier ?? fallbackURL.flatMap { Bundle(url: $0)?.bundleIdentifier }
        return AppControlRunResult(
            requestedName: requested,
            matchedName: name,
            bundleIdentifier: bundleIdentifier,
            processIdentifier: app.pid,
            launched: launched,
            activated: activated,
            terminated: terminated
        )
    }
}
