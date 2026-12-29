import Darwin
import AppKit
import Foundation
import NativeAgentChromeRelayCore
import PersistenceCore
import NativeAgentCore
import DeskCore
import NativeAgentShared
// Blueprint: | `ChromeControlRuntime+ConnectionEvidence.swift` | `ChromeControlRuntime`; Historical facts never prove connection. |

struct ChromeConnectionFacts: Codable {
    var extensionReload: JSONValue?
    var extensionReloadAt: Date?
    var relayConnectedAt: Date?
    var extensionVersion: String?
    var extensionCode: String?
    var extensionSeenAt: Date?
    var handshakeAt: Date?
    var handshakeResult: String?
    var handshakeReason: String?
    var extensionError: String?
    var extensionErrorAt: String?

    func write(to url: URL) throws {
        try DurableFiles.writeDataAtomicDurable(try JSONEncoder().encode(self), to: url)
    }
}

final class ChromeBrowserLaunchObserver: Sendable {
    private let observation: MacWorkspaceObservation
    private let termination: MacWorkspaceObservation

    @MainActor init(onLaunch: @escaping @Sendable (pid_t) -> Void, onExit: @escaping @Sendable (pid_t) -> Void) {
        let center = NSWorkspace.shared.notificationCenter
        let token = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.google.Chrome", !app.isTerminated else { return }
            onLaunch(app.pid)
        }
        observation = MacWorkspaceObservation(center: center, token: token)
        let exit = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.google.Chrome" else { return }
            onExit(app.processIdentifier)
        }
        termination = MacWorkspaceObservation(center: center, token: exit)
    }

    func cancel() { observation.stop(); termination.stop() }
}

extension ChromeControlRuntime {
    public func setupConnectionStatus(fresh: Bool = false, context: MacOperationContext) async -> (state: ChromeControlConnectionState, enabled: Bool,
        diagnostics: [String: JSONValue], pause: ChromeControlRuntimeError?) {
        let enabled = await transportAvailable()
        let authorityFailure = enabled ? nil : transportAuthorityFailure
        let pause = enabled ? nil : transportPause
        let browsers = await Self.runningChromeProcesses()
        readExtensionFiles(fresh: fresh, context: context)
        reconcileReloadBrowser(browsers)
        var diagnostics = connectionDiagnostics(browsers: browsers)
        if let failure = authorityFailure {
            diagnostics["authority_error"] = .string(failure.localizedDescription)
            diagnostics["chrome_control_enabled"] = failure is ToolFailureError ? .null : .bool(false)
            if let failure = failure as? ToolFailureError, let owner = failure.owner {
                diagnostics["remedy"] = Repair.remedy(owner: owner, nextCall: nil, tap: failure.tap)
            } else if let failure = failure as? ChromeControlRuntimeError {
                diagnostics["remedy"] = failure.remedy
                if case .paused = failure { diagnostics["chrome_control_enabled"] = .null }
            }
        }
        return (connectionState, enabled, diagnostics, pause)
    }

    public func verifySetup(since selectedAt: Date, context: MacOperationContext) async throws {
        if try await connects(since: selectedAt, within: 30, context: context) { return }
        let down = await currentDisconnection(context: context)
        throw ToolFailureError(down.reason, effects: .occurred, owner: "Chrome native messaging / " + down.side,
            nextCall: ToolFailureError.call("app", ["action": .string("chrome.status")]), recovery: .inspect)
    }

    func connects(since: Date? = nil, within seconds: Double, context: MacOperationContext) async throws -> Bool {
        do {
            return try await OperationWaitBudget.withDeadline(seconds: seconds, budget: context.waitBudget, { budget in
                try await context.holding(\.deadline, budget.deadline) { context in
                    try await self.waitForSetup(since: since, context: context)
                }
            })
        } catch is OperationWaitBudget.Exceeded {
            try Task.checkCancellation()
            return false
        }
    }

    private func waitForSetup(since selectedAt: Date?, context: MacOperationContext) async throws -> Bool {
        let events = connectionStates(), asked = selectedAt ?? Date()
        readExtensionFiles(fresh: true, context: context)
        for await _ in events {
            try Task.checkCancellation()
            if let selectedAt {
                if let seen = facts.extensionSeenAt, seen >= selectedAt, acceptedExtensionMatchesShipped == true { return true }
            } else if connectionState == .connected { return true }
            if let at = handshakeAt, at >= asked, facts.handshakeResult == "rejected" { break }
            if await transportAvailable() == false {
                if let pause = transportPause {
                    let remedy = pause.remedy?.objectValue
                    throw ToolFailureError(pause.localizedDescription + " Chrome extension setup could not be verified.",
                        effects: .occurred, owner: remedy?["owner"]?.stringValue, tap: remedy?["tap"]?.stringValue,
                        personDecides: remedy?["kind"] == .string("person_decides"))
                }
                break
            }
        }
        try Task.checkCancellation()
        return false
    }

    public func recordCaptureError(_ reason: String, tabID: Int64, at: Date = Date(), installation: UUID? = nil) {
        if let installation, channel?.installation != installation { return }
        captureErrors[tabID] = .object([
            "error": .string(ContextSecretContentPolicy.redactedFragment(reason)), "at": Self.dateJSON(at),
            "provenance": .string("raw view · Chrome capture failure; no page news was produced"),
        ])
    }

    private func connectionDiagnostics(browsers: [pid_t]) -> [String: JSONValue] {
        let running = !browsers.isEmpty
        let refusal = relayRefusal()
        let currentRefusal = currentRefusal(refusal.record, browsers: browsers)
        let reload = currentReloadReceipt
        let disconnected = disconnection(chromeRunning: running, refusal: currentRefusal)
        let connectedAt = actingChannel == nil ? nil : handshakeAt
        func standing(_ at: Date?) -> Bool { connectedAt.map { (at ?? .distantPast) > $0 } ?? true }
        let refused = standing(refusal.record?.recordedAt) ? refusal.record : nil
        let erred = standing(facts.extensionErrorAt.flatMap(NativeTimestampFormat.parseISO8601)) ? facts.extensionError : nil
        var diagnostics: [String: JSONValue] = [
            "app_listener_up": .bool(listenerDescriptor >= 0),
            "runtime_started_at": Self.dateJSON(runtimeStartedAt),
            "listener_started_at": Self.dateJSON(listenerStartedAt),
            "app_listener_error": listenerFailure.map(JSONValue.string) ?? .null,
            "chrome_running": .bool(running),
            "relay_last_connected_at": Self.dateJSON(facts.relayConnectedAt),
            "extension_version_last_seen": facts.extensionVersion.map(JSONValue.string) ?? .null,
            "extension_running_version": channel != nil ? facts.extensionVersion.map(JSONValue.string) ?? .null : .null,
            "extension_shipped_version": extensionFiles.map { .string($0.shippedVersion) } ?? .null,
            "extension_files_version": extensionFiles.map { .string($0.diskVersion) } ?? .null,
            "extension_running_code": channel != nil ? facts.extensionCode.map(JSONValue.string) ?? .null : .null,
            "extension_files_code": extensionFiles?.code.map(JSONValue.string) ?? .null,
            "extension_code_matches_folder": acceptedExtensionMatchesFolder.map(JSONValue.bool) ?? .null,
            "extension_path": extensionFiles.map { .string($0.path) } ?? .null,
            "extension_version_check_error": extensionFilesError.map(JSONValue.string) ?? .null,
            "extension_reload": reload,
            "extension_reload_last_seen": facts.extensionReload ?? .null,
            "extension_version_note": extensionVersionNote.map(JSONValue.string) ?? .null,
            "extension_last_seen_at": Self.dateJSON(facts.extensionSeenAt),
            "extension_connected_since_runtime_start": .bool(extensionConnectedThisRun),
            "relay_connected": .bool(channel != nil || connectingChannel != nil),
            "handshake_result": .string(
                channel != nil
                    ? (actingChannel != nil
                        ? "accepted" : "extension_upgrade_required") : connectingChannel != nil ? "extension_attach_pending" : "not_connected"),
            "handshake_at": channel != nil || connectingChannel != nil ? Self.dateJSON(handshakeAt) : .null,
            "handshake_reason": .null,
            "last_handshake_result": facts.handshakeResult.map(JSONValue.string) ?? .null,
            "last_handshake_at": Self.dateJSON(facts.handshakeAt),
            "last_handshake_reason": facts.handshakeReason.map { .string("last seen handshake rejection: " + $0) } ?? .null,
            "diagnostic_storage_error": factsStorageError.map(JSONValue.string) ?? .null,
            "relay_refusal_storage_error": refusal.error.map(JSONValue.string) ?? .null,
            "relay_refusal_current": .bool(currentRefusal != nil),
            "relay_refusal_check": currentRefusal.map { .string($0.check) } ?? .null,
            "relay_refusal_os_status": currentRefusal?.osStatus.map { .int(Int64($0)) } ?? .null,
            "relay_refusal_reason": currentRefusal.map { .string($0.reason) } ?? .null,
            "last_relay_refusal_reason": refused.map { .string("last seen relay refusal: " + $0.reason) } ?? .null,
            "last_relay_refusal_at": Self.dateJSON(refused?.recordedAt),
            "last_extension_error": erred.map { .string("last extension error: " + $0) } ?? .null,
            "last_extension_error_at": erred == nil ? .null : facts.extensionErrorAt.map(JSONValue.string) ?? .null,
            "down_side": actingChannel != nil ? .null : .string(disconnected.side),
            "connection_note": actingChannel != nil ? .string("The app accepted the relay and confirmed the extension's protocol greeting.")
                : .string(disconnected.reason),
            "provenance": .string(
                """
                    raw view · Chrome native messaging transport, registered unpacked and bundled manifests, Chrome profile preferences, app listener, \
                    macOS running-application inventory and running-code signature validation; last-seen facts are historical observations.
                    """),
        ]
        if reload != .null, reload == facts.extensionReload {
            diagnostics.removeValue(forKey: "extension_reload_last_seen")
            diagnostics["extension_reload_is_current"] = .bool(true)
        }
        return diagnostics
    }

    private var extensionVersionNote: String? {
        guard let files = extensionFiles, let running = facts.extensionVersion, channel != nil else { return extensionFilesError }
        let reload = switch acceptedExtensionMatchesShipped {
        case true?: ". No reload is needed."
        case false?: ". It needs chrome.reload_extension."
        case nil: ""
        }
        return "Chrome is running extension \(running) from \(files.path); NativeAgent ships \(files.shippedVersion)" + reload
    }

    @MainActor static func runningChromeProcesses() -> [pid_t] {
        NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == "com.google.Chrome" && !$0.isTerminated }.map(\.pid)
    }

    private func relayRefusal() -> (record: ChromeRelayRefusal?, error: String?) {
        do { return (try ChromeRelayRefusal.read(socketPath: socketPath), nil) }
        catch { return (nil, "Chrome relay refusal could not be read: \(error.localizedDescription)") }
    }

    private func currentRefusal(_ record: ChromeRelayRefusal?, browsers: [pid_t]) -> ChromeRelayRefusal? {
        guard channel == nil, connectingChannel == nil else { return nil }
        let candidates = ([record].compactMap { $0 } + Array(signatureFailures.values)).filter {
            browsers.contains($0.browserPID) && $0.browserBirthStamp != nil
                && ChromeHostIdentity.processBirthStamp($0.browserPID) == $0.browserBirthStamp
                && $0.recordedAt > (facts.relayConnectedAt ?? .distantPast)
                && ($0.scope == .browser || $0.recordedAt >= (listenerStartedAt ?? runtimeStartedAt))
        }
        return candidates.max { $0.recordedAt < $1.recordedAt }
    }

    public func observeBrowserLaunches() async {
        guard !runtimeStopped, browserObservationID == nil else { return }
        let policy = policyGeneration
        guard await transportAvailable(), !runtimeStopped, policy == policyGeneration,
              browserObservationID == nil else { return }
        let id = UUID()
        browserObservationID = id
        let observer = await ChromeBrowserLaunchObserver { [weak self] pid in
            Task { await self?.checkBrowserSignature(pid, observation: id) }
        } onExit: { [weak self] pid in
            Task { await self?.browserEnded(pid, observation: id) }
        }
        guard !runtimeStopped, browserObservationID == id else { observer.cancel(); return }
        browserLaunchObserver = observer
        let processes = await Self.runningChromeProcesses()
        guard !runtimeStopped, browserObservationID == id else { return }
        for pid in processes { await checkBrowserSignature(pid, observation: id) }
    }

    private func browserEnded(_ pid: pid_t, observation: UUID) async {
        let browsers = await Self.runningChromeProcesses()
        guard browserObservationID == observation, !browsers.contains(pid) else { return }
        reconcileReloadBrowser(browsers)
        if connectedBrowserPID == pid {
            pages.end(error: ChromeControlRuntimeError.conversationContext("Chrome closed."))
        }
    }

    private func checkBrowserSignature(_ pid: pid_t, observation: UUID) async {
        guard browserObservationID == observation,
              await Self.runningChromeProcesses().contains(pid),
              browserObservationID == observation,
              let birth = ChromeHostIdentity.processBirthStamp(pid) else { return }
        do {
            _ = try ChromeHostIdentity.checkedBrowserSigningIdentifier(forProcess: pid)
            signatureFailures.removeValue(forKey: pid)
        } catch let failure as ChromeHostIdentity.SigningFailure {
            guard ChromeHostIdentity.processBirthStamp(pid) == birth,
                  await Self.runningChromeProcesses().contains(pid),
                  browserObservationID == observation else { return }
            let refusal = ChromeRelayRefusal(scope: .browser, check: failure.check, osStatus: failure.status,
                                            reason: failure.localizedDescription, browserPID: pid)
            signatureFailures = signatureFailures.filter { ChromeHostIdentity.processBirthStamp($0.key) == $0.value.browserBirthStamp }
            signatureFailures[pid] = refusal
            guard !signatureFailureNoted else { return }
            signatureFailureNoted = true
            let message = """
                Chrome's running-browser signature check failed: \(failure.localizedDescription) The relay will refuse Chrome until this check is fixed. \
                raw view · macOS running Chrome process and ChromeHostIdentity signature validation; no page was read.
                """
            let id = "chrome-browser-signature-\(ProcessInfo.processInfo.operatingSystemVersionString)-\(failure.check)-\(failure.status)"
            do { try await signatureFailureNote(id, message) }
            catch {
                guard browserObservationID == observation else { return }
                nativeLog("[NativeAgent] Chrome signature failure note could not be saved: %@; %@", error.localizedDescription, message)
            }
        } catch { nativeLog("[NativeAgent] Chrome browser signature check failed: %@", error.localizedDescription) }
    }

    static func dateJSON(_ date: Date?) -> JSONValue {
        date.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null
    }

    private func disconnection(chromeRunning: Bool, refusal: ChromeRelayRefusal?) -> (side: String, reason: String) {
        let result: (side: String, reason: String)
        if channel != nil, actingChannel == nil {
            result = (
                "extension_upgrade",
                extensionReload?.reason
                    ?? extensionFilesError ?? (extensionHasTabProtocol
                        ? "The connected Chrome extension is too old to hold a form while it is filled and report what an act did, so acts in Chrome are refused until it is updated. Reading still works."
                        : "The connected Chrome extension needs the shipped tab protocol before Chrome control is ready."))
        } else if listenerDescriptor < 0 {
            result = ("app_listener", "NativeAgent's Chrome listener is not running. " + (listenerFailure ?? "No app-side listener is available."))
        } else if !chromeRunning { result = ("chrome", "Chrome is not running.") }
        else if connectingChannel != nil { result = ("extension_attach", "The app accepted the relay; the extension's attach greeting is still pending.") }
        else if let refusal { result = ("relay_refusal", "Chrome relay refused at \(refusal.check): \(refusal.reason)") }
        else if extensionFiles == nil {
            result = (
                "extension_setup",
                "The NativeAgent extension is not set up in Chrome. \(extensionFilesError ?? "")")
        } else { result = ("extension_link", "Chrome is running, but NativeAgent has no accepted extension connection. The app listener is up.") }
        return (result.side, actingChannel != nil
            ? "The Chrome extension reconnected while this request was being refused. Nothing was sent." : result.reason)
    }

    private func currentDisconnection(context: MacOperationContext) async -> (side: String, reason: String) {
        let browsers = await Self.runningChromeProcesses()
        let refusal = currentRefusal(relayRefusal().record, browsers: browsers)
        readExtensionFiles(context: context)
        return disconnection(chromeRunning: !browsers.isEmpty, refusal: refusal)
    }

    func attachedChannel(acting: Bool = false, context: MacOperationContext) async throws -> ChromeControlChannel {
        while true {
            try Task.checkCancellation()
            guard !context.expired else { throw context.cancellationError }
            guard !runtimeStopped else { throw ChromeControlRuntimeError.stopped }
            if attaching {
                await linkChanged.park(budget: context.waitBudget)
                continue
            }
            if let active = acting ? actingChannel : readyChannel, active.tabs() != nil { return active }
            if channel == nil, let transportAuthorityFailure { throw transportAuthorityFailure }
            let failure = await connectionFailure(context: context)
            try Task.checkCancellation()
            guard !context.expired else { throw context.cancellationError }
            guard !runtimeStopped else { throw ChromeControlRuntimeError.stopped }
            if attaching { continue }
            if let active = acting ? actingChannel : readyChannel, active.tabs() != nil { return active }
            throw failure
        }
    }

    func connectionFailure( context: MacOperationContext) async -> ToolFailureError {
        let disconnected = await currentDisconnection(context: context)
        if runtimeStopped || actingChannel != nil || disconnected.side == "extension_attach" {
            let reason = runtimeStopped ? "Chrome control has stopped." : disconnected.reason
            return ToolFailureError(reason
                + " Read chrome.status, then do what you meant again once connected.",
                effects: .none, owner: "Chrome native messaging / extension attach",
                nextCall: ToolFailureError.call("app", ["action": .string("chrome.status")]), recovery: .inspect)
        }
        guard channel == nil else {
            return ToolFailureError(disconnected.reason + " Call chrome.setup.",
                effects: .none, owner: "Chrome native messaging / " + disconnected.side,
                nextCall: ToolFailureError.call("app", ["action": .string("chrome.setup")]))
        }
        return BrowserConnectionMirror.refusal(owner: "Chrome native messaging / " + disconnected.side)
    }

    func recordHandshake(_ result: String, reason: String? = nil) {
        handshakeAt = Date()
        facts.handshakeAt = handshakeAt
        facts.handshakeResult = result
        facts.handshakeReason = reason
        saveConnectionFacts()
        publishConnectionState()
    }

    func saveConnectionFacts() {
        do {
            try facts.write(to: URL(fileURLWithPath: socketPath + ".connection-facts.json"))
            factsStorageError = nil
        } catch {
            let message = "Chrome connection facts could not be saved: \(error.localizedDescription)"
            factsStorageError = message
            nativeLog("[NativeAgent] %@", message)
        }
    }
}
