import Dispatch
import Darwin
import Foundation
import NativeAgentShared
import NativeAgentChromeRelayCore
import PersistenceCore
import DeskCore
import NativeAgentCore
// Blueprint: | `ChromeControlRuntime.swift` | Chrome relay listener, handshake ownership, effect authority and teardown |

public actor ChromeControlRuntime {
    public struct ConnectionDidChange: NotificationCenter.AsyncMessage {
        public typealias Subject = ChromeControlRuntime
    }
    public typealias Authority = @Sendable (SecurityOriginContext?, Turn?) async throws -> Void

    private let authority: Authority
    var transportAuthorityFailure: (any Error)?
    var transportPause: ChromeControlRuntimeError? {
        guard let failure = transportAuthorityFailure as? ChromeControlRuntimeError, case .paused = failure else { return nil }
        return failure
    }
    let socketPath: String
    private let manageNativeHostRegistration: Bool
    var listenerDescriptor: Int32 = -1
    private var acceptTask: Task<Void, Never>?
    var channel: ChromeControlChannel?
    var connectingChannel: ChromeControlChannel?
    package nonisolated let pages = ChromePageWatches()
    private var connectingWalls: Set<String>?
    private var connectingTab: JSONValue?
    private(set) var browserBirth: UInt64?
    private var greeting = false
    var linkChanged = ScopedWaiter()
    var attaching: Bool { greeting || extensionReload?.pending == true }
    var extensionCanReload = false
    var extensionHasTabProtocol = false
    var readyChannel: ChromeControlChannel? { extensionHasTabProtocol ? channel : nil }
    var extensionReportsWhatItDid = false
    var actingChannel: ChromeControlChannel? { extensionReportsWhatItDid ? readyChannel : nil }
    var extensionConnectedThisRun = false
    let runtimeStartedAt = Date()
    var listenerStartedAt: Date?
    var listenerFailure: String?
    var facts = ChromeConnectionFacts()
    var factsStorageError: String?
    var handshakeAt: Date?
    let signatureFailureNote: @Sendable (String, String) async throws -> Void
    let wallsMoved: @Sendable (ChromeControlRuntime) async -> Void
    var standingWalls: Set<String>?
    var browserLaunchObserver: ChromeBrowserLaunchObserver?
    var browserObservationID: UUID?
    var runtimeStopped = false
    var signatureFailureNoted = false
    var signatureFailures: [pid_t: ChromeRelayRefusal] = [:]
    var captureErrors: [Int64: JSONValue] = [:]
    let conversationTabs: ChromeConversationTabs
    var groupTabs: [Int64: ChromeConversationTab] = [:]
    var releasedTabs: [JSONValue] = []
    var busyConversations: Set<String> = []
    private var connectionObservers: [UUID: AsyncStream<ChromeControlConnectionState>.Continuation] = [:]
    private var lastPublishedConnectionState: ChromeControlConnectionState?
    private var activeTab: (tab: ChromeActiveTab, observedAt: Date)?
    private var activeTabObservers: [UUID: AsyncStream<ChromeActiveTab?>.Continuation] = [:]
    var extensionFileReader = ChromeExtensionFiles()
    var extensionFiles: (path: String, diskVersion: String, shippedVersion: String, code: String?)?
    var extensionFilesError: String?
    var extensionFileEvents: FileChangeEvents?
    var extensionFileTask: Task<Void, Never>?
    var extensionFilePaths = Set<URL>()
    var extensionFileAccess: [URL: Bool] = [:]
    var connectedBrowserPID: pid_t?
    var automaticReloadPairs: Set<String> = []
    var extensionReload: ExtensionReloadAttempt?
    var reloadPreflightFailure: JSONValue?
    final class ReloadWait {
        let done = ScopedWaiter()
        var result: Result<JSONValue, Error>?
    }
    var reloadWaiters: [UUID: ReloadWait] = [:]
    var reconnectDeadline: Task<Void, Never>?

    var connectionState: ChromeControlConnectionState {
        readyChannel != nil ? .connected : (facts.extensionSeenAt != nil ? .disconnected : .extensionNotLoaded)
    }

    public func connectionStates() -> AsyncStream<ChromeControlConnectionState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<ChromeControlConnectionState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.yield(connectionState)
        guard !runtimeStopped else { continuation.finish(); return stream }
        connectionObservers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeConnectionObserver(id) }
        }
        return stream
    }

    private func removeConnectionObserver(_ id: UUID) {
        connectionObservers.removeValue(forKey: id)
    }

    public func activeTabUpdates() -> AsyncStream<ChromeActiveTab?> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<ChromeActiveTab?>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.yield(channel != nil && !runtimeStopped ? activeTab?.tab : nil)
        guard !runtimeStopped else { continuation.finish(); return stream }
        activeTabObservers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeActiveTabObserver(id) }
        }
        return stream
    }

    private func removeActiveTabObserver(_ id: UUID) {
        activeTabObservers.removeValue(forKey: id)
    }

    private func receiveActiveTab(_ payload: JSONValue, installation: UUID) {
        if connectingChannel?.installation == installation { connectingTab = payload; return }
        guard !runtimeStopped, channel?.installation == installation else { return }
        let tab: ChromeActiveTab?
        switch payload {
        case .null:
            tab = nil
        case .object(let fields):
            guard case .int(let windowID)? = fields["windowId"], let windowId = Int(exactly: windowID), windowId >= 0,
                  case .int(let tabID)? = fields["tabId"], let tabId = Int(exactly: tabID), tabId >= 0,
                  case .bool(let audible)? = fields["audible"] else { return }
            let title = fields["title"]?.stringValue
            let url = fields["url"]?.stringValue
            guard title != nil || fields["title"] == .null,
                  url != nil || fields["url"] == .null else { return }
            tab = ChromeActiveTab(windowId: windowId, tabId: tabId, title: title, url: url, audible: audible)
        default:
            return
        }
        let changed = tab != activeTab?.tab
        activeTab = tab.map { ($0, Date()) }
        if changed, channel != nil { publishActiveTab() }
    }

    private func receiveWalls(_ standing: Set<String>, installation: UUID) {
        if connectingChannel?.installation == installation { connectingWalls = standing; return }
        guard !runtimeStopped, channel?.installation == installation else { return }
        standingWalls = standing
        Task { await wallsMoved(self) }
    }

    private func publishActiveTab() {
        for observer in activeTabObservers.values { observer.yield(activeTab?.tab) }
    }

    private func clearActiveTab() {
        activeTab = nil
        if channel != nil { publishActiveTab() }
    }

    func publishConnectionState() {
        let state = connectionState
        for observer in connectionObservers.values { observer.yield(state) }
        BrowserConnectionMirror.set(state, attaching: channel == nil && attaching)
        guard state != lastPublishedConnectionState else { return }
        lastPublishedConnectionState = state
        NotificationCenter.default.post(ConnectionDidChange())
    }

    func linkSettled() {
        linkChanged.resume()
        linkChanged = ScopedWaiter()
        publishConnectionState()
    }

    private func connectionEnded(installation: UUID, context: MacOperationContext) async {
        guard channel?.installation == installation else { return }
        clearActiveTab()
        channel = nil
        publishConnectionState()
        guard !runtimeStopped, !greeting, listenerDescriptor >= 0 else { return }
        let socket = ChromeHostIdentity.FileIdentity(path: socketPath)
        let token = ChromeHostIdentity.FileIdentity(path: ChromeHostIdentity.tokenPath(forSocketPath: socketPath))
        guard socket == nil || token == nil, socket == nil || socket == socketIdentity, token == nil || token == tokenIdentity else { return }
        closeListener()
        await reconcilePolicy(context: context)
    }
    var listenerGeneration: UInt64 = 0
    var policyGeneration: UInt64 = 0
    private var handshakingDescriptors: [Int32: UInt64] = [:]
    private var socketIdentity: ChromeHostIdentity.FileIdentity?
    private var tokenIdentity: ChromeHostIdentity.FileIdentity?

    deinit {
        browserLaunchObserver?.cancel()
        reconnectDeadline?.cancel()
        extensionFileTask?.cancel()
        extensionFileEvents?.cancel()
        for observer in activeTabObservers.values { observer.finish() }
    }

    public init(
        socketPath: String = ChromeControlRuntime.defaultSocketPath(),
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        manageNativeHostRegistration: Bool = !UserDefaults.standard.bool(forKey: "NativeAgentSecondaryInstall"),
        signatureFailureNote: @escaping @Sendable (String, String) async throws -> Void = { _, message in nativeLog("[NativeAgent] %@", message) },
        wallsMoved: @escaping @Sendable (ChromeControlRuntime) async -> Void = { _ in },
        authority: Authority? = nil
    ) {
        self.socketPath = socketPath
        self.conversationTabs = .of(dataRoot)
        self.manageNativeHostRegistration = manageNativeHostRegistration
        self.authority = authority ?? { @Sendable origin, turn in
            try await TrustCenter(dataRoot: dataRoot).authorizeChromeControlEffect(origin: origin, turn: turn)
        }
        self.signatureFailureNote = signatureFailureNote
        self.wallsMoved = wallsMoved
        let factsURL = URL(fileURLWithPath: socketPath + ".connection-facts.json")
        if FileManager.default.fileExists(atPath: factsURL.path) {
            do {
                var restored = try JSONDecoder().decode(ChromeConnectionFacts.self, from: Data(contentsOf: factsURL))
                let didSettleReload = Self.settleRestoredReload(&restored)
                self.facts = restored
                if didSettleReload {
                    do { try restored.write(to: factsURL) }
                    catch { self.factsStorageError = "Chrome connection facts could not be saved: \(error.localizedDescription)" }
                }
            }
            catch { self.factsStorageError = "Chrome connection facts could not be read: \(error.localizedDescription)" }
        }
    }

    func authorizeEffect(origin: SecurityOriginContext?, turn: Turn?) async throws {
        guard !runtimeStopped else { throw ChromeControlRuntimeError.stopped }
        do { try await authority(origin, turn) }
        catch ChromeControlAuthorityError.disabled {
            throw ChromeControlRuntimeError.disabled
        } catch ChromeControlAuthorityError.paused(let reason, let remedy) {
            throw ChromeControlRuntimeError.paused(reason: reason, remedy: remedy)
        } catch {
            throw ToolFailureError("Chrome control authority is unavailable: " + error.localizedDescription,
                effects: .none, owner: "trust/policy.json",
                tap: "NativeAgent > Trust > What I may do > My saved permissions > Authorize Safe")
        }
        guard !runtimeStopped else { throw ChromeControlRuntimeError.stopped }
    }

    func transportAvailable() async -> Bool {
        guard !runtimeStopped else {
            transportAuthorityFailure = ChromeControlRuntimeError.stopped
            return false
        }
        let origin = SecurityOriginContext(surface: "chat", source: "chrome_transport", isRemote: false)
        do {
            try await authorizeEffect(origin: origin, turn: nil)
            guard !runtimeStopped else {
                transportAuthorityFailure = ChromeControlRuntimeError.stopped
                return false
            }
            transportAuthorityFailure = nil
            return true
        } catch {
            transportAuthorityFailure = error
            return false
        }
    }

    public func reconcilePolicy( context: MacOperationContext) async {
        guard !runtimeStopped else { return }
        policyGeneration &+= 1
        let generation = policyGeneration
        let enabled = await transportAvailable()
        guard generation == policyGeneration else { return }
        guard enabled else {
            let pause = transportPause
            await stopLocked(pause: pause)
            guard generation == policyGeneration else { return }
            if let pause {
                OrganPulse.recordOff("chrome_relay", because: pause.localizedDescription)
            } else if let failure = transportAuthorityFailure as? ToolFailureError {
                OrganPulse.record("chrome_relay", .failed, note: failure.message)
            } else {
                do {
                    if manageNativeHostRegistration { try ChromeNativeHostRegistration.uninstall() }
                    listenerFailure = nil
                } catch {
                    let reason = "Chrome native-host removal failed: \(error.localizedDescription)"
                    listenerFailure = reason
                    OrganPulse.record("chrome_relay", .failed, note: reason)
                    return
                }
                OrganPulse.recordOff("chrome_relay", because: "Chrome control is turned off")
            }
            return
        }
        do {
            try startListenerIfNeeded( context: context)
            if manageNativeHostRegistration, BrowserConnectionMirror.usesChrome { try ChromeNativeHostRegistration.install() }
            readExtensionFiles( context: context)
            await observeBrowserLaunches()
            guard !runtimeStopped, generation == policyGeneration else { return }
            OrganPulse.record("chrome_relay", .worked, note: "listening")
        } catch {
            listenerFailure = error.localizedDescription
            await stopLocked()
        }
    }

    public func existingPageAddress(host: String, tabID: Int64? = nil, context: MacOperationContext) async throws -> [String: JSONValue] {
        guard await transportAvailable() else { throw transportAuthorityFailure! }
        let connection = try await attachedChannel(context: context)
        return try await connection.existingPageAddress(host: host, tabID: tabID)
    }

    public func pageChanges(host: String, tabID: Int64, context: MacOperationContext, id: UUID = UUID()) async throws
        -> AsyncThrowingStream<JSONValue, Error> {
        guard await transportAvailable() else { throw transportAuthorityFailure! }
        let connection = try await attachedChannel(context: context)
        return try await connection.pageChanges(id: id, host: host, tabID: tabID)
    }

    public func stop() async {
        guard !runtimeStopped else { return }
        runtimeStopped = true
        policyGeneration &+= 1
        let observers = connectionObservers.values
        connectionObservers.removeAll()
        for observer in observers { observer.yield(.disconnected); observer.finish() }
        await settle { await self.stopLocked() }
    }

    private func beginHandshake(_ descriptor: Int32, generation: UInt64) -> Bool {
        guard generation == listenerGeneration else { return false }
        handshakingDescriptors[descriptor] = generation
        greeting = true
        publishConnectionState()
        return true
    }

    private func listenerEnded(generation: UInt64, error: Int32) async {
        guard generation == listenerGeneration else { return }
        listenerFailure = "NativeAgent's Chrome listener stopped accepting connections (errno \(error))."
        await stopLocked()
    }

    private func finishHandshake(_ descriptor: Int32, generation: UInt64, rejection: String?, browserPID: pid_t?, context: MacOperationContext) async {
        guard handshakingDescriptors[descriptor] == generation else { return }
        handshakingDescriptors.removeValue(forKey: descriptor)
        guard generation == listenerGeneration else {
            _ = Darwin.shutdown(descriptor, SHUT_RDWR)
            Darwin.close(descriptor)
            return
        }
        defer {
            if generation == listenerGeneration {
                greeting = false
                linkSettled()
            }
        }
        if let rejection {
            recordHandshake("rejected", reason: rejection)
            _ = Darwin.shutdown(descriptor, SHUT_RDWR)
            Darwin.close(descriptor)
            return
        }
        facts.relayConnectedAt = Date()
        recordHandshake("relay_accepted")
        await installAcceptedDescriptor(descriptor, generation: generation, browserPID: browserPID, context: context)
    }

    private func startListenerIfNeeded( context: MacOperationContext) throws {
        guard !runtimeStopped else { throw ChromeControlRuntimeError.stopped }
        guard listenerDescriptor < 0 else { return }
        let expectedPeers = try expectedPeerExecutablePaths()
        let parent = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        guard socketPath.utf8CString.count <= MemoryLayout<sockaddr_un>.size - 2 else {
            throw ChromeControlRuntimeError.socketPathTooLong
        }
        let token = ChromeControlHandshake.mintToken()
        let tokenPath = ChromeHostIdentity.tokenPath(forSocketPath: socketPath)
        let staging = parent.appendingPathComponent(UUID().uuidString)
        try DurableFiles.writeDataAtomicDurable(Data(token.utf8), to: staging)
        guard let staged = ChromeHostIdentity.FileIdentity(path: staging.path) else { throw ChromeControlRuntimeError.unsafeSocketPath }
        defer {
            if ChromeHostIdentity.FileIdentity(path: staging.path) == staged { try? FileManager.default.removeItem(at: staging) }
        }
        let firstStart = listenerStartedAt == nil
        if firstStart { try unlinkSocketIfPresent(path: socketPath) }
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw ChromeControlRuntimeError.socketFailure(errno) }
        listenerDescriptor = descriptor
        try bindUnixSocket(descriptor: descriptor, path: socketPath)
        guard let bound = ChromeHostIdentity.FileIdentity(path: socketPath) else { throw ChromeControlRuntimeError.unsafeSocketPath }
        socketIdentity = bound
        let flags = firstStart ? UInt32(0) : UInt32(RENAME_EXCL)
        guard unsafe renamex_np(staging.path, tokenPath, flags) == 0 else { throw ChromeControlRuntimeError.socketFailure(errno) }
        tokenIdentity = staged
        guard Darwin.listen(descriptor, 1) == 0 else { throw ChromeControlRuntimeError.socketFailure(errno) }
        guard ChromeHostIdentity.FileIdentity(path: socketPath) == bound,
              ChromeHostIdentity.FileIdentity(path: tokenPath) == staged else { throw ChromeControlRuntimeError.unsafeSocketPath }
        guard unsafe chmod(socketPath, 0o600) == 0 else { throw ChromeControlRuntimeError.socketFailure(errno) }
        listenerStartedAt = Date()
        listenerFailure = nil
        listenerGeneration &+= 1
        let generation = listenerGeneration
        let acceptQueue = DispatchQueue(label: "com.nativeagent.chromecontrol.accept", qos: .utility)
        acceptTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                let (accepted, acceptError) = await offPool(acceptQueue) {
                    let accepted = Darwin.accept(descriptor, nil, nil)
                    return (accepted, accepted < 0 ? errno : 0)
                }
                if accepted < 0 {
                    if acceptError == EINTR { continue }
                    await self?.listenerEnded(generation: generation, error: acceptError)
                    break
                }
                guard let self else {
                    _ = Darwin.shutdown(accepted, SHUT_RDWR)
                    Darwin.close(accepted)
                    break
                }
                guard await self.beginHandshake(accepted, generation: generation) else {
                    _ = Darwin.shutdown(accepted, SHUT_RDWR)
                    Darwin.close(accepted)
                    continue
                }
                let outcome = await offPool(acceptQueue) { () -> (rejection: String?, browserPID: pid_t?) in
                    do {
                        let browserPID = try ChromeControlHandshake.validateConnection(
                            descriptor: accepted, expecting: expectedPeers, token: token
                        )
                        try ChromeControlHandshake.sendHelloAck(descriptor: accepted, generation: generation)
                        return (nil, browserPID)
                    } catch { return (error.localizedDescription, nil) }
                }
                await self.finishHandshake(accepted, generation: generation, rejection: outcome.rejection, browserPID: outcome.browserPID, context: context)
            }
        }
    }

    private func expectedPeerExecutablePaths() throws -> Set<String> {
        let relay = ChromeNativeHostRegistration.bundledRelayURL()
        guard FileManager.default.isExecutableFile(atPath: relay.path) else {
            throw ChromeControlRuntimeError.handshakeRejected("the bundled Chrome relay executable is unavailable.")
        }
        return [relay.resolvingSymlinksInPath().path]
    }

    private func installAcceptedDescriptor(_ descriptor: Int32, generation: UInt64, browserPID: pid_t?, context: MacOperationContext) async {
        guard generation == listenerGeneration,
              await transportAvailable(),
              listenerDescriptor >= 0 || !manageNativeHostRegistration,
              generation == listenerGeneration else {
            Darwin.close(descriptor)
            return
        }
        let installation = UUID()
        connectingTab = nil
        connectingWalls = nil
        let next = ChromeControlChannel(descriptor: descriptor, installation: installation, pages: pages, onReloadFailure: { [weak self] id, reason in
            Task { await self?.extensionReloadFailed(id: id, reason: reason) }
        }, onCaptureFailure: { [weak self] tabID, reason, at in
            Task { await self?.recordCaptureError(reason, tabID: tabID, at: at, installation: installation) }
        }, onTabReleased: { [weak self] tab in
            await self?.recordReleasedTab(tab, installation: installation)
        }, onActiveTabChanged: { [weak self] payload in
            await self?.receiveActiveTab(payload, installation: installation)
        }, onWallsChanged: { [weak self] standing in
            await self?.receiveWalls(standing, installation: installation)
        }) { [weak self] in
            Task { await self?.connectionEnded(installation: installation, context: context) }
        }
        connectingChannel = next
        let previous = channel
        let confirms: Bool
        await next.start(context: context)
        do {
            let response = try await next.request(action: .attach, payload: ["confirmAttach": .bool(true)], context: context)
            guard case .object(let envelope) = response, case .object(let result)? = envelope["result"],
                  result["hostId"] == .string("com.nativeagent.chrome"), result["protocolVersion"] == .int(1),
                  case .string(let version)? = result["extensionVersion"], !version.isEmpty,
                  version.utf8.count <= 128, ChromeExtensionFiles.components(version) != nil else {
                throw ChromeControlRuntimeError.handshakeRejected("the extension returned an invalid attach greeting.")
            }
            guard generation == listenerGeneration, connectingChannel === next, await transportAvailable(),
                  generation == listenerGeneration, connectingChannel === next else {
                if connectingChannel === next { connectingChannel = nil }
                await next.shutdown(error: ChromeControlRuntimeError.disconnected)
                return
            }
            if let returning = result["returningFrom"] {
                guard case .string(let token) = returning, let id = UUID(uuidString: token),
                      channel == nil || channel?.installation == id else {
                    throw ChromeControlRuntimeError.handshakeRejected("This worker's connection was superseded.")
                }
            }
            guard let tabs = next.tabs() else { throw ChromeControlRuntimeError.disconnected }
            let capabilities: [JSONValue] = if case .array(let list)? = result["capabilities"] { list } else { [] }
            let hasTabs = result["tabs"]?.arrayValue != nil && capabilities.contains(.string("tab.close"))
            guard hasTabs || readyChannel == nil else {
                throw ChromeControlRuntimeError.handshakeRejected("A worker without the tab protocol cannot replace the connected extension.")
            }
            confirms = capabilities.contains(.string("attach.accepted"))
            extensionCanReload = capabilities.contains(.string("extension.reload"))
            extensionHasTabProtocol = hasTabs
            extensionReportsWhatItDid = ["receipts.observed", "forms.held", "presses.inside_only"].allSatisfy { capabilities.contains(.string($0)) }
            groupTabs = tabs
            if case .object(let error)? = result["lastExtensionError"],
               case .string(let message)? = error["message"], !message.isEmpty, message.utf8.count <= 4096 {
                facts.extensionError = message
                if case .string(let at)? = error["at"] { facts.extensionErrorAt = at }
            }
            facts.extensionVersion = version
            if let attempt = extensionReload, attempt.pending,
               case .object(let evidence)? = result["reloadEvidence"], evidence["reloadId"] == .string(attempt.id),
               evidence["runningVersion"] == .string(version),
               case .int(let attempts)? = evidence["attempts"], (1...2).contains(attempts) {
                extensionReload?.attempts = Int(attempts)
            }
            facts.extensionCode = if case .string(let code)? = result["codeDigest"], code.count == 16,
                                     code.allSatisfy(\.isHexDigit) { code } else { nil }
            facts.extensionSeenAt = Date()
        } catch {
            if connectingChannel === next, generation == listenerGeneration {
                let reason = (error as? ChromeControlRuntimeError).map { failure in
                    if case .handshakeRejected = failure { return failure.localizedDescription }
                    return "Chrome handshake rejected: extension attach failed: \(failure.localizedDescription)"
                } ?? "Chrome handshake rejected: extension attach failed: \(error.localizedDescription)"
                recordHandshake("rejected", reason: reason)
                connectingChannel = nil
            }
            await next.shutdown(error: error)
            return
        }
        let birth = browserPID.flatMap { ChromeHostIdentity.processBirthStamp($0) }
        let sameBrowser = birth != nil && birth == browserBirth && browserPID == connectedBrowserPID
        let watches = pages.attach(channel: installation, tabs: extensionHasTabProtocol ? groupTabs : [:], sameBrowser: sameBrowser)
        connectingChannel = nil
        channel = next
        connectedBrowserPID = browserPID
        browserBirth = birth
        extensionConnectedThisRun = true
        if confirms { next.confirmAttach(pages: watches, context: context) }
        receiveActiveTab(connectingTab ?? .null, installation: installation)
        if let connectingWalls { receiveWalls(connectingWalls, installation: installation) }
        connectingTab = nil
        connectingWalls = nil
        recordHandshake("accepted")
        if let previous { await previous.shutdown(error: ChromeControlRuntimeError.disconnected) }
        guard channel === next else { return }
        readExtensionFiles(fresh: true, context: context)
        if let attempt = extensionReload, attempt.pending, let version = facts.extensionVersion {
            let running = facts.extensionCode, folder = extensionFiles?.code
            if browserPID != attempt.browserPID || browserPID.flatMap({ ChromeHostIdentity.processBirthStamp($0) }) != attempt.browserBirthStamp {
                finishExtensionReload(phase: "failed", after: version, folderCode: folder, reason: "The reconnect came from a different Chrome process.")
            } else if acceptedExtensionMatchesShipped == false {
                finishExtensionReload(phase: "stale", after: version, afterCode: running, folderCode: folder,
                    reason: """
                        Reloaded, but the running version/code (\(version) / \(running ?? "unavailable")) does not match the registered folder at the \
                        shipped version (\(extensionFiles?.diskVersion ?? "unavailable") / \(folder ?? "unavailable"), shipped \(attempt.shipped), at \
                        \(attempt.path).
                        """)
            } else if acceptedExtensionMatchesShipped == true, let running {
                let evidence = "; running and folder code both report \(running) (before: \(attempt.beforeCode ?? "none reported"))"
                finishExtensionReload(phase: "succeeded", after: version, afterCode: running, folderCode: folder,
                    reason: "Reload verified by the extension's accepted reconnect and running version" + evidence + ".")
            } else {
                finishExtensionReload(phase: "failed", after: version, afterCode: running, folderCode: folder,
                    reason: """
                        Chrome reconnected, but running or folder code identity is unavailable. Check the extension files and reload explicitly; the \
                        installed code has not been verified.
                        """)
            }
        }
        await reloadIfNeeded( context: context)
    }

    private func stopLocked(pause: ChromeControlRuntimeError? = nil) async {
        browserObservationID = nil
        browserLaunchObserver?.cancel()
        browserLaunchObserver = nil
        extensionFileTask?.cancel()
        extensionFileTask = nil
        extensionFileEvents?.cancel()
        extensionFileEvents = nil
        reconnectDeadline?.cancel()
        reconnectDeadline = nil
        if extensionReload?.pending != true || (!runtimeStopped && pause == nil) {
            let waiters = reloadWaiters.values
            reloadWaiters.removeAll()
            for waiter in waiters {
                waiter.result = .failure(runtimeStopped ? ChromeControlRuntimeError.stopped : ChromeControlRuntimeError.disconnected)
                waiter.done.resume()
            }
        }
        if extensionReload?.pending == true {
            finishExtensionReload(
                phase: "unconfirmed",
                reason: (pause.map { $0.localizedDescription + " " } ?? "") + """
                    Chrome transport stopped before the extension reload could be verified; its effect is unknown. Check chrome.status; no automatic retry.
                    """, interruptionRemedy: pause?.remedy)
        }
        let existing = channel
        let existingConnecting = connectingChannel
        clearActiveTab()
        if runtimeStopped {
            for observer in activeTabObservers.values { observer.finish() }
            activeTabObservers.removeAll()
        }
        channel = nil
        connectingChannel = nil
        greeting = false
        linkSettled()
        closeListener()
        let shutdownError: any Error = runtimeStopped ? ChromeControlRuntimeError.stopped
            : transportAuthorityFailure ?? ChromeControlRuntimeError.disconnected
        pages.end(error: shutdownError)
        if let existing {
            await existing.shutdown(error: shutdownError)
        }
        if let existingConnecting {
            await existingConnecting.shutdown(error: shutdownError)
        }
    }

    private func closeListener() {
        acceptTask?.cancel()
        acceptTask = nil
        listenerGeneration &+= 1
        for descriptor in handshakingDescriptors.keys {
            _ = Darwin.shutdown(descriptor, SHUT_RDWR)
        }
        if listenerDescriptor >= 0 {
            _ = Darwin.shutdown(listenerDescriptor, SHUT_RDWR)
            Darwin.close(listenerDescriptor)
            listenerDescriptor = -1
        }
        if let socketIdentity, socketIdentity == ChromeHostIdentity.FileIdentity(path: socketPath) {
            try? unlinkSocketIfPresent(path: socketPath)
        }
        socketIdentity = nil
        let tokenPath = ChromeHostIdentity.tokenPath(forSocketPath: socketPath)
        if let tokenIdentity, tokenIdentity == ChromeHostIdentity.FileIdentity(path: tokenPath) {
            try? FileManager.default.removeItem(atPath: tokenPath)
        }
        tokenIdentity = nil
    }

    package func bodyTabs(for pid: pid_t) async -> (active: ChromeActiveTab?, observedAt: Date?, owned: [Int64])? {
        guard connectedBrowserPID == pid, let rows = readyChannel?.tabs() else { return nil }
        return (activeTab?.tab, activeTab?.observedAt, rows.keys.sorted())
    }

    public static func defaultSocketPath() -> String {
        InstallPaths.current.chromeSocket.path
    }
}

private func bindUnixSocket(descriptor: Int32, path: String) throws {
    var address = sockaddr_un()
    let pathBytes = path.utf8CString
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutablePointer(to: &address.sun_path) { tuplePointer in
        unsafe tuplePointer.withMemoryRebound(to: Int8.self, capacity: pathBytes.count) { pointer in
            for (index, byte) in pathBytes.enumerated() { unsafe pointer[index] = byte }
        }
    }
    let result = withUnsafePointer(to: &address) { pointer in
        unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            unsafe Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard result == 0 else { throw ChromeControlRuntimeError.socketFailure(errno) }
}

private func unlinkSocketIfPresent(path: String) throws {
    var info = stat()
    guard unsafe lstat(path, &info) == 0 else {
        if errno == ENOENT { return }
        throw ChromeControlRuntimeError.socketFailure(errno)
    }
    guard (info.st_mode & S_IFMT) == S_IFSOCK else {
        throw ChromeControlRuntimeError.unsafeSocketPath
    }
    guard unsafe unlink(path) == 0 else { throw ChromeControlRuntimeError.socketFailure(errno) }
}
