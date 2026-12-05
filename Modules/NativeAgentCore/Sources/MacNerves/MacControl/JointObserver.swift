import AppKit
import ApplicationServices
import CoreFoundation
import CoreGraphics
import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `JointObserver.swift` | Foreground Accessibility subscription, refresh and run-loop shutdown |

// Its observation thread owns the AX observer, elements and CF run-loop sources.
final class JointObserver: @unchecked Sendable {
    let pid: pid_t
    private weak var owner: MacBodyNerve?
    private struct State {
        var focus: MacBodyNerve.Focus?
        var loop: HeldHandle<CFRunLoop>?
        var stopping: Bool {
            if case .ended? = focus { return true }
            return false
        }
    }
    private let state = Mutex(State())
    private let focusReady = ScopedWaiter()
    private var focusInstalled: Set<String> = []
    private var bodyEnabled = false
    private static let focusKinds = [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification, kAXTitleChangedNotification]
    private var observer: AXObserver?
    private var bindings: [(AXUIElement, String)] = []
    private var registered: [(AXUIElement, String)] = []
    private var scheduled = false
    private var agentDriven = false
    private var focusedWindow: AXUIElement?
    private var windowNumber: Int?
    private var sheet: AXUIElement?
    private var sheetWindow: AXUIElement?
    private let app: AXUIElement

    init(pid: pid_t, owner: MacBodyNerve, agentDriven: Bool) {
        self.pid = pid
        self.owner = owner
        self.agentDriven = agentDriven
        app = AXUIElementCreateApplication(pid)
    }

    var focusUnavailable: Bool {
        state.withLock {
            if case .unavailable? = $0.focus { return true }
            return false
        }
    }

    func awaitFocus() async -> MacBodyNerve.Focus {
        await focusReady.park()
        return state.withLock { $0.focus ?? .ended }
    }

    private func finishFocus(_ status: MacBodyNerve.Focus) {
        state.withLock { state in
            if !state.stopping { state.focus = status }
        }
        focusReady.resume()
    }

    func bodyChanged() {
        state.withLock { state in
            guard !state.stopping, let loop = state.loop?.value else { return }
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [self] in updateBody() }
            CFRunLoopWakeUp(loop)
        }
    }

    func stop() {
        state.withLock { state in
            state.focus = .ended
            if let loop = state.loop?.value {
                CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
                CFRunLoopWakeUp(loop)
            }
        }
        focusReady.resume()
    }

    private struct Failure: LocalizedError {
        let operation: String
        let code: AXError
        var errorDescription: String? { "\(operation) returned AX error \(code.rawValue)." }
    }

    private func bounded<Value>(_ el: AXUIElement, _ operation: String, _ call: () throws -> Value) throws -> Value {
        if state.withLock({ $0.stopping }) { throw CancellationError() }
        let bound = AXUIElementSetMessagingTimeout(el, 0.25)
        guard bound == .success else { throw Failure(operation: operation, code: bound) }
        defer { _ = AXUIElementSetMessagingTimeout(el, 0) }
        return try call()
    }

    private func value(_ el: AXUIElement?, _ key: String) throws -> CFTypeRef? {
        guard let el else { return nil }
        var result: CFTypeRef?
        switch try bounded(el, key, { unsafe AXUIElementCopyAttributeValue(el, key as CFString, &result) }) {
        case .success: return result
        case .attributeUnsupported, .noValue: return nil
        case let code: throw Failure(operation: key, code: code)
        }
    }

    private func element(_ raw: CFTypeRef?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    func run() {
        let current = HeldHandle(CFRunLoopGetCurrent()!)
        guard state.withLock({ state in
            guard !state.stopping else { return false }
            state.loop = current
            return true
        }) else { return }
        defer { state.withLock { $0.loop = nil } }
        do {
            var created: AXObserver?
            let status = unsafe AXObserverCreate(pid, { _, element, name, ref in
                if let ref { unsafe Unmanaged<JointObserver>.fromOpaque(ref).takeUnretainedValue().edge(element, name as String) }
            }, &created)
            guard status == .success, let created else { throw Failure(operation: "AXObserverCreate", code: status) }
            observer = created
            let source = AXObserverGetRunLoopSource(created)
            CFRunLoopAddSource(current.value, source, .defaultMode)
            defer {
                CFRunLoopRemoveSource(current.value, source, .defaultMode)
                registered.removeAll()
                bindings.removeAll()
                observer = nil
            }
            var unsupported: [String] = []
            do {
                for name in Self.focusKinds {
                    let code = try bounded(app, name) {
                        unsafe AXObserverAddNotification(created, app, name as CFString, Unmanaged.passUnretained(self).toOpaque())
                    }
                    switch code {
                    case .success, .notificationAlreadyRegistered: focusInstalled.insert(name)
                    case .notificationUnsupported, .notImplemented: unsupported.append(name)
                    default: throw Failure(operation: name, code: code)
                    }
                }
                finishFocus(focusInstalled.isEmpty ? .unavailable("No focus notification is supported.") : .ready(unsupported: unsupported))
            } catch { finishFocus(.unavailable(error.localizedDescription)) }
            updateBody()
            if !state.withLock({ $0.stopping }) { CFRunLoopRun() }
        } catch {
            owner?.published(["status": .string("unavailable"), "cause": .string(error.localizedDescription)],
                             by: self, agentDriven: agentDriven, creationFailed: true)
            finishFocus(.unavailable(error.localizedDescription))
        }
    }

    private func releaseBody() {
        bodyEnabled = false
        if let observer {
            for (el, name) in registered { AXObserverRemoveNotification(observer, el, name as CFString) }
        }
        registered.removeAll()
        bindings.removeAll()
        focusedWindow = nil
        sheet = nil
        sheetWindow = nil
    }

    private func updateBody() {
        guard owner?.wantsBody(self) == true else { releaseBody(); return }
        do {
            if !bodyEnabled { try enableBody() }
            try autoreleasepool { try refresh() }
        } catch { failed(error) }
    }

    private func enableBody() throws {
        let flag = MacChromiumAccessibility.Flag.manualAccessibility.rawValue
        var writable = DarwinBoolean(false)
        let probe = try bounded(app, flag) { AXUIElementIsAttributeSettable(app, flag as CFString, &writable) }
        guard [.success, .attributeUnsupported, .noValue, .notImplemented].contains(probe) else {
            throw Failure(operation: flag, code: probe)
        }
        if probe == .success, writable.boolValue {
            let code = try bounded(app, flag) { AXUIElementSetAttributeValue(app, flag as CFString, kCFBooleanTrue) }
            guard [.success, .attributeUnsupported].contains(code) else { throw Failure(operation: flag, code: code) }
        }
        bodyEnabled = true
    }

    private func failed(_ error: Error) {
        guard !(error is CancellationError) else { return }
        releaseBody()
        owner?.published(["status": .string("unavailable"), "cause": .string(error.localizedDescription)], by: self, agentDriven: agentDriven)
    }

    private func edge(_ target: AXUIElement, _ kind: String) {
        guard !state.withLock({ $0.stopping }) else { return }
        var own = owner?.isActing(pid: pid) == true
        if Self.focusKinds.contains(kind) { owner?.focus(kind, source: self, agentDriven: own) }
        guard owner?.wantsBody(self) == true else { return }
        do {
            if kind == kAXUIElementDestroyedNotification {
                registered.removeAll { CFEqual($0.0, target) }
                bindings.removeAll { CFEqual($0.0, target) }
            }
            if kind == kAXSheetCreatedNotification, try value(target, kAXRoleAttribute) as? String == kAXSheetRole,
               let parent = element(try value(target, kAXParentAttribute)) {
                sheet = target
                sheetWindow = parent
                let number = focusedWindow.flatMap { CFEqual($0, parent) ? windowNumber : nil }
                owner?.sheet(on: parent, number: number, source: self)
                own = own && owner?.isActing(pid: pid) == true
            }
            if kind == kAXUIElementDestroyedNotification, let observed = sheet, CFEqual(observed, target) {
                sheet = nil
                sheetWindow = nil
            }
        } catch { failed(error); return }
        agentDriven = scheduled ? agentDriven && own : own
        guard !scheduled else { return }
        scheduled = true
        CFRunLoopPerformBlock(CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue) { [self] in
            scheduled = false
            guard owner?.wantsBody(self) == true else { return }
            do { try autoreleasepool { try refresh() } } catch { failed(error) }
        }
    }

    private func subscribe(window: AXUIElement?, focus: AXUIElement?) throws {
        guard let observer else { return }
        let appKinds = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowCreatedNotification,
                        kAXFocusedUIElementChangedNotification, kAXSheetCreatedNotification, kAXDrawerCreatedNotification]
        var wanted = appKinds.filter { !focusInstalled.contains($0) }.map { (app, $0) }
        if let window { wanted += [kAXTitleChangedNotification, kAXUIElementDestroyedNotification,
                                    kAXSheetCreatedNotification, kAXDrawerCreatedNotification].map { (window, $0) } }
        if let focus { wanted.append((focus, kAXSelectedTextChangedNotification)) }
        if let sheet { wanted.append((sheet, kAXUIElementDestroyedNotification)) }
        func contains(_ rows: [(AXUIElement, String)], _ row: (AXUIElement, String)) -> Bool {
            rows.contains { CFEqual($0.0, row.0) && $0.1 == row.1 }
        }
        for (el, name) in registered where !contains(wanted, (el, name)) {
            let code = try bounded(el, name) { AXObserverRemoveNotification(observer, el, name as CFString) }
            guard [.success, .invalidUIElement, .notificationNotRegistered, .notificationUnsupported].contains(code)
            else { throw Failure(operation: name, code: code) }
        }
        registered.removeAll { !contains(wanted, $0) }
        for (el, name) in wanted where !contains(bindings, (el, name)) {
            let code = try bounded(el, name) {
                unsafe AXObserverAddNotification(observer, el, name as CFString, Unmanaged.passUnretained(self).toOpaque())
            }
            switch code {
            case .success, .notificationAlreadyRegistered: registered.append((el, name))
            case .notificationUnsupported, .notImplemented: break
            default: throw Failure(operation: name, code: code)
            }
        }
        guard !focusInstalled.isEmpty || !registered.isEmpty else { throw Failure(operation: "Window observation", code: .notificationUnsupported) }
        bindings = wanted
    }

    private func refresh() throws {
        func values(_ element: AXUIElement?, _ keys: [String]) throws -> MacAXAttributeRead.Values {
            guard let element else { return MacAXAttributeRead.Values() }
            return try bounded(element, keys.joined(separator: ", ")) { try MacAXAttributeRead.batch(element, keys) }
        }
        let application = try values(app, [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute])
        let window = try element(application[kAXFocusedWindowAttribute])
        let focus = try element(application[kAXFocusedUIElementAttribute])
        focusedWindow = window
        windowNumber = nil
        try subscribe(window: window, focus: focus)
        let windowValues = try values(window, [kAXTitleAttribute, kAXDocumentAttribute, "AXSheets", kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute])
        let title = try windowValues[kAXTitleAttribute] as? String
        let titleObservedAt = title.map { _ in Date() }
        let focusValues = try values(focus, [kAXRoleAttribute, kAXSelectedTextRangeAttribute])
        var fields: [String: JSONValue] = ["status": .string("available")]
        fields["title"] = title.map(JSONValue.string)
        fields["document"] = (try windowValues[kAXDocumentAttribute] as? String).map(JSONValue.string)
        fields["focused_role"] = (try focusValues[kAXRoleAttribute] as? String).map(JSONValue.string)
        if let sheets = try windowValues["AXSheets"] as? [AXUIElement] { fields["has_sheet"] = .bool(!sheets.isEmpty) }
        if try windowValues[kAXRoleAttribute] as? String == kAXSheetRole { fields["has_sheet"] = .bool(true) }
        if let window, let sheetWindow, CFEqual(window, sheetWindow) { fields["has_sheet"] = .bool(true) }
        if let selected = try focusValues[kAXSelectedTextRangeAttribute], CFGetTypeID(selected) == AXValueGetTypeID() {
            var range = CFRange()
            if unsafe AXValueGetValue(selected as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 {
                fields["selection_length"] = .int(Int64(range.length))
                fields["has_selection"] = .bool(range.length > 0)
            }
        }
        if let position = try windowValues[kAXPositionAttribute], CFGetTypeID(position) == AXValueGetTypeID() {
            let size: CFTypeRef?
            do { size = try windowValues[kAXSizeAttribute] }
            catch {
                fields["attribute_gaps"] = .array([.string(error.localizedDescription)])
                size = nil
            }
            var point = CGPoint.zero, extent = CGSize.zero
            if let size, CFGetTypeID(size) == AXValueGetTypeID(),
               unsafe AXValueGetValue(position as! AXValue, .cgPoint, &point), unsafe AXValueGetValue(size as! AXValue, .cgSize, &extent) {
                let frame = MacAXFrame(x: point.x, y: point.y, w: extent.width, h: extent.height)
                let matches = SystemMacVisualObstructionProbe.windows().filter { $0.ownerPID == pid && MacAXWindowIdentity.rectsMatch($0.frame, frame) }
                if matches.count == 1 {
                    windowNumber = matches[0].number
                    fields["window_id"] = .int(Int64(matches[0].number))
                }
            }
        }
        owner?.published(fields, by: self, agentDriven: agentDriven, titleObservedAt: titleObservedAt)
    }
}
