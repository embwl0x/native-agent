import Darwin
import Foundation
import NativeAgentChromeRelayCore
import PersistenceCore
import NativeAgentCore
import DeskCore
import NativeAgentShared
// Blueprint: | `ChromeControlRuntime+Reload.swift` | Accept Chrome reload only on a tab-ready reconnect with matching shipped identity, browser PID and birth stamp |

extension ChromeControlRuntime {
    private static let unconfirmedReloadRemedy = JSONValue.object([
        "kind": .string("inspect"),
        "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("chrome.status")])]),
        "instruction": .string("Check the accepted Chrome version before relying on the reload."),
    ])

    static func settleRestoredReload(_ facts: inout ChromeConnectionFacts) -> Bool {
        guard case .object(var receipt)? = facts.extensionReload,
              let status = receipt["status"]?.stringValue,
              ExtensionReloadAttempt.isPending(status) else { return false }
        let settledAt = Date()
        receipt["status"] = .string("unconfirmed")
        receipt["completed_at"] = dateJSON(settledAt)
        receipt["reason"] = .string("NativeAgent restarted before it could verify the Chrome extension reload. Its effect is unknown.")
        receipt["remedy"] = unconfirmedReloadRemedy
        facts.extensionReload = .object(receipt)
        facts.extensionReloadAt = settledAt
        return true
    }

    var acceptedExtensionMatchesFolder: Bool? {
        guard channel != nil, let running = facts.extensionCode, let folder = extensionFiles?.code else { return nil }
        return running == folder
    }

    var acceptedExtensionMatchesShipped: Bool? {
        guard readyChannel != nil, let files = extensionFiles, let version = facts.extensionVersion,
              let matchesFolder = acceptedExtensionMatchesFolder else { return nil }
        return matchesFolder && version == files.shippedVersion && files.diskVersion == files.shippedVersion
    }

    public enum ReloadSource: String, Sendable, Codable { case automatic, manual, verb }
    struct ExtensionReloadAttempt: Codable {
        let id: String
        let source: ReloadSource
        let before: String
        let beforeCode: String?
        var diskCode: String?
        let shipped: String
        let path: String
        let browserPID: pid_t
        let browserBirthStamp: UInt64
        let startedAt: Date
        var phase = "sending"
        var after: String?
        var afterCode: String?
        var completedAt: Date?
        var reason: String?
        var interruptionRemedy: JSONValue?
        var attempts: Int?
        var pending: Bool { Self.isPending(phase) }
        static func isPending(_ phase: String) -> Bool { phase == "sending" || phase == "awaiting_reconnect" }
        var receipt: JSONValue { .object([
            "id": .string(id), "action": .string("chrome.reload_extension"),
            "source": .string(source.rawValue),
            "front_app_changed": .bool(false), "focus_changed": .bool(false),
            "status": .string(phase), "before_version": .string(before),
            "attempts": attempts.map { JSONValue.int(Int64($0)) } ?? .null,
            "after_version": after.map(JSONValue.string) ?? .null,
            "before_code": beforeCode.map(JSONValue.string) ?? .null,
            "after_code": afterCode.map(JSONValue.string) ?? .null,
            "folder_code": diskCode.map(JSONValue.string) ?? .null,
            "shipped_version": .string(shipped), "extension_path": .string(path),
            "started_at": ChromeControlRuntime.dateJSON(startedAt),
            "completed_at": ChromeControlRuntime.dateJSON(completedAt),
            "reason": reason.map(JSONValue.string) ?? .null,
            "remedy": remedy,
            "provenance": .string("raw view · Chrome native messaging reload transport and accepted reconnect version; no page snapshot was read."),
        ]) }
        private var remedy: JSONValue {
            guard completedAt != nil, phase != "succeeded" else { return .null }
            if let interruptionRemedy { return interruptionRemedy }
            if phase == "unconfirmed" { return ChromeControlRuntime.unconfirmedReloadRemedy }
            return Repair.remedy(owner: "Chrome / extension reload", nextCall: .object(["tool": .string("app"),
                "input": .object(["action": .string("chrome.reload_extension")])]), tap: nil)
        }
    }
    var currentReloadReceipt: JSONValue {
        if extensionReload?.pending == true { return extensionReload!.receipt }
        let latest = reloadPreflightFailure ?? extensionReload?.receipt ?? facts.extensionReload
        if acceptedExtensionMatchesShipped == true, let files = extensionFiles {
            if case .object(let receipt)? = latest, receipt["status"] == .string("succeeded"),
               receipt["after_version"] == .string(files.shippedVersion),
               receipt["after_code"] == facts.extensionCode.map(JSONValue.string),
               receipt["folder_code"] == files.code.map(JSONValue.string) { return .object(receipt) }
            if case .object(let receipt)? = latest, receipt["status"] == .string("failed"),
               let completed = facts.extensionReloadAt, let seen = facts.extensionSeenAt,
               completed >= seen {
                return .object(receipt)
            }
            return .object([
                "status": .string("matched"), "running_version": .string(files.shippedVersion),
                "shipped_version": .string(files.shippedVersion),
                "running_code": facts.extensionCode.map(JSONValue.string) ?? .null,
                "folder_code": files.code.map(JSONValue.string) ?? .null,
                "reason": .string("The accepted extension's running code matches the registered folder at the shipped version."),
                "provenance": .string(
                    "raw view · accepted Chrome extension greeting and registered folder code digest; previous reload attempts are last-seen history."),
            ])
        }
        if case .object(let receipt)? = latest,
           receipt["status"] != .string("succeeded"), receipt["status"] != .string("matched") { return .object(receipt) }
        return .null
    }

    func readExtensionFiles(fresh: Bool = false, context: MacOperationContext) {
        let access = Dictionary(uniqueKeysWithValues: extensionFilePaths.map {
            ($0, FileManager.default.isReadableFile(atPath: $0.path))
        })
        if !fresh, extensionFileEvents != nil, access == extensionFileAccess {
            return
        }
        defer { publishConnectionState() }
        do {
            extensionFiles = try extensionFileReader.read()
            extensionFilesError = nil
        } catch {
            extensionFiles = nil
            extensionFilesError = "Chrome extension version check failed: \(error.localizedDescription)"
        }
        let paths = extensionFileReader.watchedPaths
        extensionFileAccess = Dictionary(uniqueKeysWithValues: paths.map {
            ($0, access[$0] ?? FileManager.default.isReadableFile(atPath: $0.path))
        })
        guard !runtimeStopped, listenerDescriptor >= 0 else { return }
        guard paths != extensionFilePaths || extensionFileEvents == nil else { return }
        extensionFileTask?.cancel()
        extensionFileEvents?.cancel()
        extensionFilePaths = paths
        let events = FileChangeEvents(paths: Array(paths))
        extensionFileEvents = events
        extensionFileTask = Task { [weak self] in
            for await _ in events.stream {
                guard !Task.isCancelled else { return }
                await self?.extensionFilesChanged(events, context: context)
            }
        }
    }

    private func extensionFilesChanged(_ events: FileChangeEvents, context: MacOperationContext) async {
        guard extensionFileEvents === events, !Task.isCancelled else { return }
        if extensionFileReader.moved { readExtensionFiles(fresh: true, context: context) }
        guard extensionFileEvents === events, !Task.isCancelled else { return }
        await reloadIfNeeded( context: context)
    }

    public func reloadExtension(source: ReloadSource = .manual, turn: Turn, context: MacOperationContext) async throws -> JSONValue {
        try await authorizeEffect(origin: turn.chromeOrigin, turn: turn)
        let joinedID = extensionReload.flatMap { $0.pending ? $0.id : nil }
        if joinedID == nil {
            readExtensionFiles( context: context)
            do {
                guard let channel else { throw await connectionFailure( context: context) }
                try await beginExtensionReload(on: channel, source: source, context: context)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return recordReloadPreflightFailure(error, source: source)
            }
            guard let attempt = extensionReload else { throw CancellationError() }
            if !attempt.pending { return attempt.receipt }
        }
        let waiter = UUID()
        try Task.checkCancellation()
        let response = ReloadWait()
        reloadWaiters[waiter] = response
        if let joinedID {
            let browsers = await Self.runningChromeProcesses()
            if extensionReload?.id == joinedID { reconcileReloadBrowser(browsers) }
        }
        await response.done.park(budget: context.waitBudget)
        reloadWaiters.removeValue(forKey: waiter)
        guard let result = response.result else { throw CancellationError() }
        return try result.get()
    }

    private func recordReloadPreflightFailure(_ error: Error, source: ReloadSource) -> JSONValue {
        var fields: [String: JSONValue] = [
            "action": .string("chrome.reload_extension"), "status": .string("failed"),
            "source": .string(source.rawValue), "effects": .string("none"),
            "front_app_changed": .bool(false), "focus_changed": .bool(false),
            "dispatched": .bool(false), "before_version": facts.extensionVersion.map(JSONValue.string) ?? .null,
            "after_version": .null, "shipped_version": extensionFiles.map { .string($0.shippedVersion) } ?? .null,
            "extension_path": extensionFiles.map { .string($0.path) } ?? .null,
            "completed_at": Self.dateJSON(Date()),
            "reason": .string(
                "Extension reload unavailable: \(error.localizedDescription). Call chrome.reload_extension after resolving this reason; no automatic retry."),
            "provenance": .string(
                "raw view · Chrome reload preflight, native connection and registered unpacked manifest; no reload was dispatched and no page was read."),
        ]
        if let failure = error as? ToolFailureError {
            fields["remedy"] = failure.remedy()
        } else if let failure = error as? ChromeControlRuntimeError {
            fields["remedy"] = failure.remedy
        }
        let receipt = JSONValue.object(fields)
        reloadPreflightFailure = receipt
        facts.extensionReload = receipt
        facts.extensionReloadAt = Date()
        saveConnectionFacts()
        return receipt
    }

    func extensionReloadFailed(id: String, reason: String) {
        guard extensionReload?.id == id else { return }
        finishExtensionReload(
            phase: "failed",
            reason: "Extension reload failed: \(reason). Call chrome.reload_extension to try explicitly; no automatic retry.")
    }

    func finishExtensionReload(phase: String, after: String? = nil, afterCode: String? = nil, folderCode: String? = nil,
                               reason: String? = nil, interruptionRemedy: JSONValue? = nil) {
        guard var attempt = extensionReload, attempt.pending else { return }
        reconnectDeadline?.cancel()
        reconnectDeadline = nil
        attempt.phase = phase
        attempt.after = after
        attempt.afterCode = afterCode
        attempt.diskCode = folderCode
        attempt.reason = reason
        attempt.interruptionRemedy = interruptionRemedy
        attempt.completedAt = Date()
        extensionReload = attempt
        facts.extensionReload = attempt.receipt
        facts.extensionReloadAt = attempt.completedAt
        saveConnectionFacts()
        let waiters = reloadWaiters.values
        reloadWaiters.removeAll()
        for waiter in waiters {
            waiter.result = .success(attempt.receipt)
            waiter.done.resume()
        }
    }

    private func beginExtensionReload(on connection: ChromeControlChannel, source: ReloadSource, context: MacOperationContext) async throws {
        guard extensionCanReload else {
            throw ToolFailureError("This Chrome extension needs to be loaded again.", effects: .none,
                owner: "Chrome / extension reload protocol",
                nextCall: ToolFailureError.call("app", ["action": .string("chrome.setup")]))
        }
        try ChromeExtensionFolder.prepare()
        readExtensionFiles(fresh: true, context: context)
        guard let files = extensionFiles, let before = facts.extensionVersion,
              let pid = connectedBrowserPID, pid > 1,
              let birthStamp = ChromeHostIdentity.processBirthStamp(pid) else {
            throw ToolFailureError(extensionFilesError
                ?? "The accepted Chrome connection has no live browser process identity for an extension reload.",
                effects: .none, owner: "Chrome / registered extension and browser identity",
                nextCall: ToolFailureError.call("app", ["action": .string("chrome.setup")]))
        }
        guard files.diskVersion == files.shippedVersion else {
            throw ToolFailureError("""
                Chrome's extension folder (\(files.path)) holds \(files.diskVersion), not the shipped \(files.shippedVersion). Load the current copy.
                """, effects: .none,
                owner: "Chrome / registered extension folder",
                nextCall: ToolFailureError.call("app", ["action": .string("chrome.setup")]))
        }
        let id = UUID().uuidString.lowercased()
        reloadPreflightFailure = nil
        extensionReload = ExtensionReloadAttempt(id: id, source: source, before: before, beforeCode: facts.extensionCode,
            diskCode: files.code, shipped: files.shippedVersion,
            path: files.path, browserPID: pid, browserBirthStamp: birthStamp, startedAt: Date())
        let pair = files.shippedVersion + "/" + before
        let insertedPair = automaticReloadPairs.insert(pair).inserted
        let generation = listenerGeneration
        defer {
            if generation == listenerGeneration, extensionReload?.id == id, extensionReload?.phase == "awaiting_reconnect" {
                reconnectDeadline?.cancel()
                reconnectDeadline = Task { [weak self, requestTimeout = ChromeControlChannel.requestTimeout] in
                    do { try await Task.sleep(for: requestTimeout) } catch { return }
                    await self?.reconnectOverdue(id)
                }
            }
        }
        do {
            let response = try await connection.request(action: .reloadExtension, payload: ["reloadId": .string(id)], context: context)
            guard generation == listenerGeneration else { return }
            guard case .object(let envelope) = response, case .object(let result)? = envelope["result"],
                  result["reloadId"] == .string(id), result["beforeVersion"] == .string(before),
                  result["status"] == .string("acknowledged") else {
                throw ChromeControlRuntimeError.invalidResponse
            }
            if extensionReload?.id == id, extensionReload?.pending == true {
                extensionReload?.phase = "awaiting_reconnect"
                extensionReload?.reason = "Reload acknowledged; awaiting the extension's accepted reconnect."
                facts.extensionReload = extensionReload?.receipt
                saveConnectionFacts()
            }
        } catch is CancellationError {
            if generation == listenerGeneration && extensionReload?.id == id {
                reconnectDeadline?.cancel()
                extensionReload = nil
                if insertedPair || source == .automatic { automaticReloadPairs.remove(pair) }
                let waiters = reloadWaiters.values
                reloadWaiters.removeAll()
                for waiter in waiters {
                    waiter.result = .failure(CancellationError())
                    waiter.done.resume()
                }
            }
            throw CancellationError()
        } catch {
            guard generation == listenerGeneration else { return }
            if extensionReload?.id == id {
                if case ChromeControlRuntimeError.outcomeUnknown = error, extensionReload?.pending == true {
                    extensionReload?.phase = "awaiting_reconnect"
                    extensionReload?.reason = """
                        Reload dispatch is unconfirmed: \(error.localizedDescription). Awaiting an accepted reconnect; the extension can retry a retained \
                        unaccepted reload once within this bound.
                        """
                    facts.extensionReload = extensionReload?.receipt
                    saveConnectionFacts()
                } else {
                    finishExtensionReload(
                        phase: "failed",
                        reason: "Extension reload failed: \(error.localizedDescription). Call chrome.reload_extension to try explicitly; no automatic retry.")
                }
            }
        }
    }

    private func reconnectOverdue(_ id: String) {
        guard extensionReload?.id == id, extensionReload?.phase == "awaiting_reconnect" else { return }
        finishExtensionReload(
            phase: "unconfirmed",
            reason: """
                No accepted extension greeting arrived within the reconnect bound. The protocol permits one retained extension retry; without its \
                greeting, neither that retry nor the after-version is confirmed. Last accepted version: \(facts.extensionVersion ?? "none"); \
                last accepted at: \(facts.extensionSeenAt.map { $0.description } ?? "never"); \
                last handshake: \(facts.handshakeReason ?? facts.handshakeResult ?? "none"); \
                last extension error: \(facts.extensionError ?? "none recorded"). Check chrome.status before relying on the installed version.
                """)
    }

    func reconcileReloadBrowser(_ browsers: [pid_t]) {
        if let attempt = extensionReload, attempt.pending,
           !browsers.contains(attempt.browserPID) || ChromeHostIdentity.processBirthStamp(attempt.browserPID) != attempt.browserBirthStamp {
            finishExtensionReload(
                phase: "failed",
                reason: "Chrome's browser process ended before the extension's reload could be verified. Call chrome.reload_extension after Chrome reconnects.")
        }
    }

    func reloadIfNeeded( context: MacOperationContext) async {
        if extensionReload?.pending != true, let next = channel, let files = extensionFiles, let running = facts.extensionVersion,
           ChromeExtensionFiles.isOlder(running, than: files.shippedVersion) {
            let pair = files.shippedVersion + "/" + running
            if await transportAvailable(), extensionReload?.pending != true, channel === next, automaticReloadPairs.insert(pair).inserted {
                do { try await beginExtensionReload(on: next, source: .automatic, context: context) }
                catch is CancellationError {}
                catch { _ = recordReloadPreflightFailure(error, source: .automatic) }
            }
        }
    }
}
