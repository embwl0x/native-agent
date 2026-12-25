import Darwin
import Dispatch
import Foundation
import Synchronization
import NativeAgentChromeRelayCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ChromeControlChannel.swift` | `ChromeControlChannel`, `ChromeConversationTab`; ordered socket effects; tab/document authority; local preview responses wait at most two seconds. |

private final class ChromeSocketHandle: Sendable {
    private struct State {
        var descriptor: Int32
        var writeDescriptor: Int32
        var shutDown = false
    }
    private let state: Mutex<State>

    init(descriptor: Int32) {
        state = Mutex(State(descriptor: descriptor, writeDescriptor: descriptor >= 0 ? Darwin.dup(descriptor) : -1))
    }

    var isOpen: Bool { state.withLock { $0.descriptor >= 0 && !$0.shutDown } }

    func fileHandle() -> FileHandle? {
        state.withLock {
            guard $0.descriptor >= 0, !$0.shutDown else { return nil }
            return FileHandle(fileDescriptor: $0.descriptor, closeOnDealloc: false)
        }
    }

    func writeFileHandle() -> FileHandle? {
        state.withLock {
            guard $0.writeDescriptor >= 0 else { return nil }
            return FileHandle(fileDescriptor: $0.writeDescriptor, closeOnDealloc: false)
        }
    }

    func shutdown() {
        state.withLock {
            guard $0.descriptor >= 0, !$0.shutDown else { return }
            $0.shutDown = true
            _ = Darwin.shutdown($0.descriptor, SHUT_RDWR)
        }
    }

    func closeReadSide() {
        let fd = state.withLock { state in
            defer { state.descriptor = -1 }
            return state.descriptor
        }
        if fd >= 0 { Darwin.close(fd) }
    }

    func closeWriteSide() {
        let fd = state.withLock { state in
            defer { state.writeDescriptor = -1 }
            return state.writeDescriptor
        }
        if fd >= 0 { Darwin.close(fd) }
    }
}

private final class ChromeRequestDispatch: Sendable {
    private let state = Mutex((cancelled: false, started: false))

    func begin() -> Bool {
        state.withLock {
            guard !$0.cancelled else { return false }
            $0.started = true
            return true
        }
    }

    @discardableResult
    func cancel() -> Bool {
        state.withLock { $0.cancelled = true; return $0.started }
    }
}

func offPool<T: Sendable>(_ queue: DispatchQueue, _ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        queue.async { continuation.resume(returning: work()) }
    }
}

actor ChromeControlChannel {
    private final class Response {
        let done = ScopedWaiter()
        var result: Result<JSONValue, Error>?
    }

    private func complete(_ response: Response, _ result: Result<JSONValue, Error>) {
        guard response.result == nil else { return }
        response.result = result
        response.done.resume()
    }

    private struct Pending {
        let expectedAction: ChromeControlEffect
        let tabID: Int64?
        let targetReceipt: [String: JSONValue]
        let driver: MacDriverBinding?
        let response: Response
        let timeout: Task<Void, Never>?
        let dispatch: ChromeRequestDispatch
        var mayPublishPage = true

        func unconfirmedFailure(_ error: Error) -> Error {
            let started = dispatch.cancel()
            guard started, expectedAction.mayChangeExternalState else { return error }
            return ChromeControlRuntimeError.outcomeUnknown(
                action: expectedAction.rawValue,
                reason: error.localizedDescription,
                remedy: (error as? ChromeControlRuntimeError)?.transportRemedy
            )
        }
    }

    private let socket: ChromeSocketHandle
    private let framer = NativeMessagingFramer()
    private nonisolated let writeQueue = DispatchQueue(
        label: "com.nativeagent.chromecontrol.write"
    )
    static let requestTimeout: Duration = .seconds(30)

    private var documentReads = false

    private func requestWindow(
        _ action: ChromeControlEffect, _ payload: [String: JSONValue], deadline: ContinuousClock.Instant?
    ) throws -> (payload: [String: JSONValue], end: ContinuousClock.Instant?) {
        let now = ContinuousClock.now
        switch action {
        case .preview: return (payload, now + .seconds(2))
        case .navigate, .snapshot, .look, .wait, .closeTab: break
        default: return (payload, now + Self.requestTimeout)
        }
        if let deadline, deadline <= now {
            throw ChromeControlRuntimeError.conversationContext("The time given ran out before Chrome was asked. Nothing was sent.")
        }
        if action == .closeTab {
            let end = now + Self.requestTimeout
            return (payload, min(deadline ?? end, end))
        }
        guard !documentReads else { return (payload, deadline) }
        var wire = payload
        wire["deadlineAtMs"] = .int(Int64(Date().timeIntervalSince1970 * 1_000 + Self.requestTimeout / .milliseconds(1)))
        return (wire, deadline)
    }

    private let onReloadFailure: @Sendable (String, String) -> Void
    private var readTask: Task<Void, Never>?
    private var driverTask: Task<Void, Never>?
    private var actionDriver: MacDriverBinding?
    private var pending: [String: Pending] = [:]
    private struct TabInventory: Sendable {
        var rows: [Int64: ChromeConversationTab]
        var closed = false
    }
    private nonisolated let tabInventory: Mutex<TabInventory>
    private var ownTabs: [Int64: ChromeConversationTab] {
        get { tabInventory.withLock { $0.rows } }
        set {
            let changed = tabInventory.withLock { inventory in
                let changed = inventory.rows.keys != newValue.keys
                inventory.rows = newValue
                return changed
            }
            if changed { NotificationCenter.default.post(ChromeControlRuntime.BodyTabsChanged()) }
        }
    }
    private var pageSnapshots: [Int64: JSONValue] = [:]
    private var pageGenerations: [Int64: Int64] = [:]
    private let onCaptureFailure: @Sendable (Int64, String, Date) -> Void
    private let onTabReleased: @Sendable (JSONValue) async -> Void
    private let onActiveTabChanged: @Sendable (JSONValue) async -> Void
    private let onWallsChanged: @Sendable (Set<String>) async -> Void
    private struct PageObserver {
        let tabID: Int64
        let host: String
        let continuation: AsyncThrowingStream<JSONValue, Error>.Continuation
    }
    private var pageObservers: [UUID: PageObserver] = [:]
    private var closed: Bool { tabInventory.withLock { $0.closed } }
    private let onDisconnect: @Sendable () -> Void

    init(descriptor: Int32, previousTabs: [Int64: ChromeConversationTab] = [:],
         onReloadFailure: @escaping @Sendable (String, String) -> Void = { _, _ in },
         onCaptureFailure: @escaping @Sendable (Int64, String, Date) -> Void = { _, _, _ in },
         onTabReleased: @escaping @Sendable (JSONValue) async -> Void = { _ in },
         onActiveTabChanged: @escaping @Sendable (JSONValue) async -> Void = { _ in },
         onWallsChanged: @escaping @Sendable (Set<String>) async -> Void = { _ in },
         onDisconnect: @escaping @Sendable () -> Void = {}) {
        socket = ChromeSocketHandle(descriptor: descriptor)
        tabInventory = Mutex(TabInventory(rows: previousTabs))
        self.onReloadFailure = onReloadFailure
        self.onCaptureFailure = onCaptureFailure
        self.onTabReleased = onTabReleased
        self.onActiveTabChanged = onActiveTabChanged
        self.onWallsChanged = onWallsChanged
        self.onDisconnect = onDisconnect
    }

    func start(context: MacOperationContext) {
        guard !closed, readTask == nil, let handle = socket.fileHandle() else { return }
        driverTask = Task { [weak self] in
            let changes = await MacAttentionSessionStore.shared.driverChanges()
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await self?.yieldInvalidDriver(context: context)
            }
        }
        let framer = self.framer
        let socket = self.socket
        let readQueue = DispatchQueue(label: "com.nativeagent.chromecontrol.read", qos: .userInitiated)
        readTask = Task.detached(priority: .userInitiated) { [weak self] in
            defer { socket.closeReadSide() }
            do {
                while !Task.isCancelled, let data = try await offPool(readQueue, {
                    Result { try framer.readMessage(from: handle) }
                }).get() {
                    let value: JSONValue = try autoreleasepool {
                        try JSONValue(fromFoundation: framer.validateJSONObject(data))
                    }
                    await self?.receive(value, context: context)
                }
                await self?.connectionEnded(error: ChromeControlRuntimeError.disconnected)
            } catch {
                await self?.connectionEnded(error: error)
            }
        }
    }

    func request(action: ChromeControlEffect, payload: [String: JSONValue], context: MacOperationContext) async throws -> JSONValue {
        if action.requiresDriver, context.driver?.allowsBackgroundEmission(context: context) != true {
            return Self.driverTakeoverResult(action: action, payload: payload, dispatched: false, context: context)
        }
        yieldInvalidDriver(context: context)
        if action.requiresDriver { actionDriver = context.driver }
        guard !closed, socket.isOpen else {
            throw ChromeControlRuntimeError.disconnected
        }
        let window = try requestWindow(action, payload, deadline: context.deadline)
        let id = UUID().uuidString.lowercased()
        let envelope = JSONValue.object([
            "version": .int(1),
            "type": .string("request"),
            "id": .string(id),
            "action": .string(action.rawValue),
            "payload": .object(window.payload),
        ])
        let data = try envelope.serializedData(pretty: false)
        let dispatch = ChromeRequestDispatch()
        let response = Response()
        let watched = context.life.map { ($0, $0.attach(life)) }
        defer { if case let (watch, id)? = watched { watch.detach(id) } }
        return try await withTaskCancellationHandler {
            let timeout: Task<Void, Never>?
            if let end = window.end {
                timeout = Task { [weak self] in
                    do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
                    await self?.timeoutRequest(id, context: context)
                }
            } else { timeout = nil }
            pending[id] = Pending(
                expectedAction: action,
                tabID: { if case .int(let id)? = payload["tabId"] { id } else { nil } }(),
                targetReceipt: payload.filter { ["snapshotId", "nodeId", "targetNodeId", "url", "tabId", "expectedUserSequence"].contains($0.key) },
                driver: action.requiresDriver ? context.driver : nil,
                response: response,
                timeout: timeout,
                dispatch: dispatch
            )
            enqueueWrite(data, dispatch: dispatch, driver: action.requiresDriver ? context.driver : nil, context: context) { [weak self] error in
                Task { await self?.failWrite(id: id, error: error) }
            }
            let done = response.done
            await Task { await done.park(budget: .init()) }.value
            return try response.result!.get()
        } onCancel: {
            dispatch.cancel()
            Task { await self.cancelRequest(id, context: context) }
        }
    }

    nonisolated var life: CallLife {
        CallLife(what: "Chrome's NativeAgent extension") { [weak self] in
            guard let self, await !self.closed, self.socket.isOpen else { return .dead("Chrome's extension connection has closed") }
            return .alive
        }
    }

    func shutdown(error: Error = ChromeControlRuntimeError.disabled) {
        endPageObservers(error: error)
        guard !closed else { return }
        let hadTabs = tabInventory.withLock { inventory in
            let hadTabs = !inventory.rows.isEmpty
            inventory.closed = true
            inventory.rows.removeAll()
            return hadTabs
        }
        if hadTabs { NotificationCenter.default.post(ChromeControlRuntime.BodyTabsChanged()) }
        closeSocket()
        readTask?.cancel(); readTask = nil
        driverTask?.cancel(); driverTask = nil
        failPending(error)
    }

    private func yieldInvalidDriver(context: MacOperationContext) {
        guard actionDriver?.handedBack == true else { return }
        actionDriver = nil
        let yielded = pending.filter { $0.value.driver?.handedBack == true }
        for (id, row) in yielded {
            let dispatched = row.dispatch.cancel()
            if dispatched {
                cancelAction(id, context: context)
                if row.expectedAction != .navigate { continue }
            }
            pending.removeValue(forKey: id)
            row.timeout?.cancel()
            complete(row.response, .success(Self.driverTakeoverResult(
                action: row.expectedAction, payload: row.targetReceipt, dispatched: dispatched, context: context)))
        }
    }

    private static func driverTakeoverResult(
        action: ChromeControlEffect, payload: [String: JSONValue], dispatched: Bool,
        context: MacOperationContext
    ) -> JSONValue {
        .object(["result": .object(payload.merging([
            "status": .string("yielded_to_user"),
            "action": .string(action.rawValue),
            "tabId": payload["tabId"] ?? .null,
            "outcome": .string(dispatched && action.mayChangeExternalState ? "outcome_unknown" : "not_performed"),
            "message": .string(MacAttentionSessionStore.driverRefusal(context: context)),
        ]) { _, new in new })])
    }

    nonisolated func tabs() -> [Int64: ChromeConversationTab]? {
        tabInventory.withLock { $0.closed ? nil : $0.rows }
    }

    func existingPageAddress(host: String, tabID: Int64?) throws -> [String: JSONValue] {
        let matches = ownTabs.compactMap { id, tab -> (Int64, JSONValue)? in
            guard tabID == nil || tabID == id,
                  let url = tab.url,
                  (host == "*" || URL(string: url)?.host?.lowercased() == host.lowercased()) else { return nil }
            return (id, tab.userSequence)
        }
        guard matches.count == 1, let (id, sequence) = matches.first else {
            throw ChromeControlRuntimeError.conversationContext(matches.isEmpty
                ? "No owned Chrome tab is available for \(host)."
                : "More than one of the agent's Chrome pages matches \(host); name the tab to read.")
        }
        return ["tab_id": .int(id), "expected_user_sequence": sequence]
    }

    func pageChanges(host: String, tabID: Int64) throws -> AsyncThrowingStream<JSONValue, Error> {
        guard ownTabs[tabID] != nil else {
            throw ChromeControlRuntimeError.conversationContext("The Chrome page observation needs one of the agent's tabs.")
        }
        if host != "*" { _ = try existingPageAddress(host: host, tabID: tabID) }
        let id = UUID()
        let pair = AsyncThrowingStream<JSONValue, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        pageObservers[id] = PageObserver(tabID: tabID, host: host.lowercased(), continuation: pair.continuation)
        if let snapshot = pageSnapshots[tabID], snapshotMatchesCurrentPage(snapshot, tabID: tabID, host: host) {
            pair.continuation.yield(snapshot)
        }
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.removePageObserver(id) } }
        return pair.stream
    }

    private func removePageObserver(_ id: UUID) { pageObservers.removeValue(forKey: id) }

    private func snapshotMatchesCurrentPage(_ value: JSONValue, tabID: Int64, host: String = "*") -> Bool {
        guard let tab = ownTabs[tabID], case .object(let snapshot) = value,
              snapshot["tabId"] == .int(tabID), snapshot["userSequence"] == tab.userSequence,
              case .string(let url)? = snapshot["url"], url == tab.url else { return false }
        return host == "*" || URL(string: url)?.host?.lowercased() == host.lowercased()
    }

    private func retainWhole(_ snapshot: [String: JSONValue], tabID: Int64) {
        guard ChromePageView.isWhole(snapshot), snapshotMatchesCurrentPage(.object(snapshot), tabID: tabID) else { return }
        pageSnapshots[tabID] = .object(snapshot)
    }

    private func invalidatePageSnapshot(tabID: Int64) {
        pageSnapshots.removeValue(forKey: tabID)
        for id in Array(pending.keys) where pending[id]?.tabID == tabID {
            pending[id]?.mayPublishPage = false
        }
    }

    private func replaceTabs(_ tabs: [Int64: ChromeConversationTab]) {
        for (id, tab) in ownTabs {
            if tabs[id]?.url != tab.url || tabs[id]?.userSequence != tab.userSequence || tabs[id] == nil {
                invalidatePageSnapshot(tabID: id)
            }
        }
        ownTabs = tabs
    }

    private func endPageObservers(tabID: Int64? = nil, error: Error) {
        for (id, observer) in pageObservers where tabID == nil || observer.tabID == tabID {
            observer.continuation.finish(throwing: error)
            pageObservers.removeValue(forKey: id)
        }
        if let tabID {
            invalidatePageSnapshot(tabID: tabID); pageGenerations.removeValue(forKey: tabID)
        } else { pageSnapshots.removeAll(); pageGenerations.removeAll() }
    }

    private func receive(_ value: JSONValue, context: MacOperationContext) async {
        guard case .object(let object) = value,
              case .int(1)? = object["version"],
              case .string(let type)? = object["type"] else {
            connectionEnded(error: ChromeControlRuntimeError.invalidResponse)
            return
        }
        if type == "event" {
            await applyEvent(object, context: context)
            return
        }
        guard type == "response", case .string(let id)? = object["id"],
              let row = pending[id] else { return }
        guard case .string(row.expectedAction.rawValue)? = object["action"],
              case .bool(let ok)? = object["ok"],
              (ok && object["result"] != nil && object["error"] == nil)
                || (!ok && object["result"] == nil && object["error"] != nil) else {
            connectionEnded(error: ChromeControlRuntimeError.invalidResponse)
            return
        }
        pending.removeValue(forKey: id)
        row.timeout?.cancel()
        if row.driver?.handedBack == true {
            var receipt = row.targetReceipt
            if case .object(let result)? = object["result"] { receipt.merge(result) { _, new in new } }
            complete(row.response, .success(Self.driverTakeoverResult(
                action: row.expectedAction, payload: receipt, dispatched: true, context: context)))
            yieldInvalidDriver(context: context)
            return
        }
        if ok {
            if row.expectedAction != .preview, case .object(let result)? = object["result"] {
                if row.expectedAction == .attach, let inventory = result["tabs"] {
                    guard case .array(let tabs) = inventory, let rebuilt = ChromeConversationTab.inventory(tabs, previous: ownTabs) else {
                        complete(row.response, .failure(ChromeControlRuntimeError.invalidResponse))
                        connectionEnded(error: ChromeControlRuntimeError.invalidResponse)
                        return
                    }
                    documentReads = result["capabilities"]?.arrayValue?.contains(.string("reads.document")) == true
                    replaceTabs(rebuilt)
                }
                if case .int(let tabID)? = result["tabId"] {
                    if row.expectedAction == .closeTab, result["tabClosed"] == .bool(true) {
                        ownTabs.removeValue(forKey: tabID)
                        endPageObservers(tabID: tabID, error: ChromeControlRuntimeError.conversationContext("The Chrome tab was closed."))
                    } else if (row.expectedAction == .navigate && result["outcome"] == .string("succeeded")) || ownTabs[tabID] != nil {
                        if row.mayPublishPage {
                            var tabs = ownTabs
                            tabs[tabID] = ChromeConversationTab(result: result, previous: ownTabs[tabID])
                            replaceTabs(tabs)
                        }
                        if row.expectedAction == .snapshot {
                            if result["format"] == .string("jpeg") || result["nodes"] == nil { pageSnapshots.removeValue(forKey: tabID) }
                            else if row.mayPublishPage { retainWhole(result, tabID: tabID) }
                        } else if row.expectedAction == .wait, row.mayPublishPage, case .object(let page)? = result["page"], page["nodes"] != nil {
                            retainWhole(page, tabID: tabID)
                        }
                    }
                }
            }
            complete(row.response, .success(value))
        } else {
            let refused = object["error"]?.objectValue
            let code = refused?["code"]?.stringValue ?? "extension_rejected"
            let message = refused?["message"]?.stringValue ?? "Chrome control action failed."
            if ["node_stale", "snapshot_stale"].contains(code),
               row.expectedAction.rawValue.hasPrefix("page.element.") || row.expectedAction == .scroll,
               let tab = row.tabID, case .int(let sequence)? = row.targetReceipt["expectedUserSequence"] {
                var result: [String: JSONValue] = ["tabId": .int(tab), "userSequence": .int(sequence),
                    "outcome": .string("refused"), "verification": .string("not_verified")]
                var receipt = result
                receipt["id"] = .string(id)
                receipt["action"] = .string(row.expectedAction.rawValue.components(separatedBy: ".").last ?? row.expectedAction.rawValue)
                receipt["snapshotId"] = row.targetReceipt["snapshotId"]
                receipt["nodeId"] = row.targetReceipt["nodeId"] ?? row.targetReceipt["targetNodeId"]
                result["receipt"] = .object(receipt)
                result["error"] = object["error"]
                result["dispatched"] = .bool(false)
                complete(row.response, .success(.object(["result": .object(result)])))
                return
            }
            let failure: ChromeControlRuntimeError = code == "read_time_ran_out"
                ? .readRanOut(message, stages: refused?["details"]?.objectValue ?? [:])
                : .extensionRejected(code: code, message: message)
            if code == "tab_not_owned", let tabID = row.tabID {
                ownTabs.removeValue(forKey: tabID)
                endPageObservers(tabID: tabID, error: failure)
            }
            if row.expectedAction == .snapshot, case .int(let tabID)? = row.targetReceipt["tabId"] {
                onCaptureFailure(tabID, "\(code): \(message)", Date())
            }
            complete(row.response, .failure(failure))
        }
    }

    private func applyEvent(_ object: [String: JSONValue], context: MacOperationContext) async {
        if object["event"] == .string("active_tab.changed") {
            if !closed, let payload = object["payload"] { await onActiveTabChanged(payload) }
            return
        }
        if object["event"] == .string("walls.changed") {
            guard !closed, case .array(let ids)? = object["payload"]?.objectValue?["walls"] else { return }
            var standing = Set<String>()
            for id in ids {
                guard case .string(let value) = id, !value.isEmpty else { return }
                standing.insert(value)
            }
            await onWallsChanged(standing)
            return
        }
        if object["event"] == .string("extension.reload_failed"),
           case .object(let payload)? = object["payload"],
           case .string(let id)? = payload["reloadId"], id.utf8.count <= 128,
           case .string(let reason)? = payload["reason"], reason.utf8.count <= 4096 {
            onReloadFailure(id, reason)
            return
        }
        if object["event"] == .string("tabs.changed"), case .object(let payload)? = object["payload"],
           case .array(let values)? = payload["tabs"] {
            guard let projected = ChromeConversationTab.inventory(values, previous: ownTabs) else { return }
            for id in ownTabs.keys where projected[id] == nil {
                endPageObservers(
                    tabID: id,
                    error: ChromeControlRuntimeError.extensionRejected(code: "tab_not_owned", message: "This tab is outside the NativeAgent group."))
            }
            replaceTabs(projected)
            return
        }
        guard case .string(let event)? = object["event"],
              case .object(let payload)? = object["payload"],
              case .int(let tabID)? = payload["tabId"] else { return }
        if event == "page.invalidated" {
            invalidatePageSnapshot(tabID: tabID)
        } else if event == "page.frame_invalidated" {
            pageSnapshots.removeValue(forKey: tabID)
        } else if event == "tab.yielded" || event == "tab.closed" {
            let reason: String = if case .string(let value)? = payload["reason"] { value }
                else { event == "tab.closed" ? "tab_closed" : "reason_unavailable" }
            let released = JSONValue.object(["tabId": .int(tabID), "reason": .string(reason),
                "at": object["occurredAt"] ?? .null, "url": payload["url"] ?? ownTabs[tabID]?.url.map(JSONValue.string) ?? .null])
            ownTabs.removeValue(forKey: tabID)
            let message = switch reason {
            case "tab_active": "The user selected this tab, so it is theirs now (tab_active)."
            case "tab_missing": "No tab \(tabID) exists any more (tab_missing)."
            case "tab_closed": "The tab was closed."
            case "outside_group", "group_changed": "The tab left the NativeAgent group (\(reason))."
            default: "This tab is the user's own now (\(reason)); use another NativeAgent tab."
            }
            let error = ChromeControlRuntimeError.extensionRejected(code: "tab_not_owned", message: message)
            endPageObservers(tabID: tabID, error: error)
            if event == "tab.yielded" { await onTabReleased(released) }
            let interrupted = pending.filter { $0.value.tabID == tabID && ![.closeTab, .handOver].contains($0.value.expectedAction) }
            for (id, row) in interrupted {
                if row.dispatch.cancel() {
                    cancelAction(id, context: context)
                    if row.expectedAction.mayChangeExternalState && row.expectedAction != .navigate { continue }
                }
                pending.removeValue(forKey: id); row.timeout?.cancel()
                complete(row.response, .failure(row.unconfirmedFailure(error)))
            }
        } else if event == "page.changed" {
            guard let tab = ownTabs[tabID], payload["userSequence"] == tab.userSequence,
                  case .int(let generation)? = payload["changeGeneration"], generation > (pageGenerations[tabID] ?? 0),
                  case .object(let snapshot)? = payload["snapshot"], snapshot["tabId"] == .int(tabID),
                  snapshot["userSequence"] == payload["userSequence"],
                  case .string? = snapshot["snapshotId"], case .array? = snapshot["nodes"],
                  snapshotMatchesCurrentPage(.object(snapshot), tabID: tabID),
                  case .string(let url)? = snapshot["url"], let host = URL(string: url)?.host?.lowercased() else { return }
            pageGenerations[tabID] = generation
            pageSnapshots[tabID] = .object(snapshot)
            for observer in pageObservers.values where observer.tabID == tabID {
                if observer.host == "*" || observer.host == host { observer.continuation.yield(.object(snapshot)) }
                else { observer.continuation.finish(throwing: ChromeControlRuntimeError.conversationContext("The Chrome page moved to another site.")) }
            }
        } else if event == "page.change_unavailable" {
            guard let tab = ownTabs[tabID], payload["userSequence"] == tab.userSequence,
                  case .object(let failure)? = payload["error"], case .string(let code)? = failure["code"],
                  case .string(let message)? = failure["message"] else { return }
            onCaptureFailure(tabID, "\(code): \(message)", Date())
        }
    }

    private nonisolated func enqueueWrite(
        _ data: Data,
        dispatch: ChromeRequestDispatch? = nil,
        driver: MacDriverBinding? = nil,
        context: MacOperationContext, onFailure: @escaping @Sendable (Error) -> Void) {
        let framer = self.framer
        let socket = self.socket
        writeQueue.async {
            if let driver, driver.handedBack {
                onFailure(ChromeControlRuntimeError.conversationContext(MacAttentionSessionStore.driverRefusal(context: context)))
                return
            }
            guard let handle = socket.writeFileHandle() else {
                onFailure(ChromeControlRuntimeError.disconnected)
                return
            }
            guard dispatch?.begin() != false else { return }
            do {
                try framer.writeMessage(data, to: handle)
            } catch {
                onFailure(error)
            }
        }
    }

    private func closeSocket() {
        let socket = self.socket
        socket.shutdown()
        if readTask == nil { socket.closeReadSide() }
        writeQueue.async { socket.closeWriteSide() }
    }

    private func failWrite(id: String, error: Error) {
        guard let row = pending.removeValue(forKey: id) else { return }
        row.timeout?.cancel()
        complete(row.response, .failure(row.unconfirmedFailure(error)))
    }

    private func timeoutRequest(_ id: String, context: MacOperationContext) {
        guard let row = pending.removeValue(forKey: id) else { return }
        row.timeout?.cancel()
        if row.dispatch.cancel() { cancelAction(id, context: context) }
        complete(row.response, .failure(row.unconfirmedFailure(ChromeControlRuntimeError.requestTimedOut)))
    }

    private func cancelAction(_ id: String, context: MacOperationContext) {
        let cancellation = JSONValue.object([
            "version": .int(1), "type": .string("event"), "event": .string("action.cancel"),
            "occurredAt": .string(NativeTimestampFormat.plainZulu(Date())),
            "payload": .object(["requestId": .string(id)]),
        ])
        if let data = try? cancellation.serializedData(pretty: false) { enqueueWrite(data, context: context) { _ in } }
    }

    private func cancelRequest(_ id: String, context: MacOperationContext) {
        guard let row = pending[id] else { return }
        let started = row.dispatch.cancel()
        if started {
            cancelAction(id, context: context)
            if row.expectedAction.mayChangeExternalState && row.expectedAction != .navigate { return }
        }
        pending.removeValue(forKey: id)
        row.timeout?.cancel()
        complete(row.response, .failure(row.unconfirmedFailure(CancellationError())))
    }

    private func connectionEnded(error: Error) {
        guard !closed else { return }
        shutdown(error: error)
        onDisconnect()
    }

    private func failPending(_ error: Error) {
        let rows = pending.values
        pending.removeAll()
        for row in rows {
            row.timeout?.cancel()
            complete(row.response, .failure(row.unconfirmedFailure(error)))
        }
    }
}

struct ChromeConversationTab: Sendable {
    let tabID: Int64
    let userSequence: JSONValue
    let title: String?
    let url: String?
    let audible: JSONValue
    let mutedInfo: JSONValue

    static func inventory(_ values: [JSONValue], previous: [Int64: Self]) -> [Int64: Self]? {
        var tabs: [Int64: Self] = [:]
        for value in values {
            guard case .object(let fields) = value, case .int(let id)? = fields["tabId"],
                  fields["userSequence"] != nil,
                  let tab = Self(result: fields, previous: previous[id]), tabs[id] == nil else { return nil }
            tabs[id] = tab
        }
        return tabs
    }

    init?(result: [String: JSONValue], previous: Self? = nil) {
        guard case .int(let id)? = result["tabId"], id >= 0 else { return nil }
        let prior = previous?.tabID == id ? previous : nil
        guard case .int(let sequence)? = result["userSequence"] ?? prior?.userSequence, sequence >= 0 else { return nil }
        tabID = id; userSequence = .int(sequence)
        title = result["title"]?.stringValue ?? prior?.title
        url = result["url"]?.stringValue ?? prior?.url
        audible = result["audible"] ?? prior?.audible ?? .null
        mutedInfo = result["mutedInfo"] ?? prior?.mutedInfo ?? .null
    }
}
