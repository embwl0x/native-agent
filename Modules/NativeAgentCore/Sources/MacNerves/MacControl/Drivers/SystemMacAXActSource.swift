import Darwin
import Foundation
import CoreFoundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ApplicationServices
import CoreGraphics
import AppKit
import Carbon
import NativeAgentShared
import Synchronization
// Blueprint: | `SystemMacAXActSource.swift` | Scoped AX mutation handles, checked target resolution and native effect gates |

public final class SystemMacAXActSource: MacAXActSource {
    struct State {
        fileprivate var table: [Int: MacAXNativeElementIdentity] = [:]
        fileprivate var nextID = 0
        var lastRaiseDiagnostic: String?
    }
    let state = Mutex(State())
    public init() {}
    private func mint(_ element: AXUIElement) -> Int {
        return state.withLock { state in
            if let existing = state.table.first(where: { CFEqual($0.value.element, element) })?.key {
                return existing
            }
            state.nextID += 1
            state.table[state.nextID] = MacAXNativeElementIdentity(element: element)
            return state.nextID
        }
    }
    func element(_ handle: Int) -> AXUIElement? {
        state.withLock { $0.table[handle] }?.element
    }
    public func namesNoSecret(_ target: MacAXActTarget, context: MacOperationContext) -> Bool {
        MacAXExecutionLane.sync {
            element(target.handle).map { MacAXAttributeRead.labelNamesNoSecret($0, role: target.role, frame: target.frame, context: context) } ?? false
        }
    }
    public func isTrusted() -> Bool {
        MacAXExecutionLane.sync { SystemPermissionPreflight.status(.accessibility) == .granted }
    }
    public func resolve(path: [Int], inAppPid pid: Int32, context: MacOperationContext) -> MacAXPidResolution {
        MacAXExecutionLane.sync {
            do { return try MacAXAttributeRead.checked(context: context) { context in resolveOnExecutionLane(path: path, pid: pid, context: context) } }
            catch { return .unavailable(error.localizedDescription) }
        }
    }
    public func resolve(menuPath: [Int], inAppPid pid: Int32, titlePath: [String]?, context: MacOperationContext) -> MacAXPidResolution {
        MacAXExecutionLane.sync {
            do { return try MacAXAttributeRead.checked(context: context) { context in resolveMenuOnExecutionLane(path: menuPath, pid: pid, titlePath: titlePath,
                context: context) } }
            catch { return .unavailable(error.localizedDescription) }
        }
    }
    private func resolveMenuOnExecutionLane(path: [Int], pid: Int32, titlePath: [String]?, context: MacOperationContext) -> MacAXPidResolution {
        guard !PersonOnlyWindows.isOwnProcess(pid) else { return .appGone }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return .appGone }
        let appElement = AXUIElementCreateApplication(pid)
        guard let current = MacAXAttributeRead.copyElement(appElement, kAXMenuBarAttribute, context: context) else {
            return .unavailable("The running app's Accessibility menu bar is unavailable.")
        }
        return resolveDescendant(path: path, from: current, titlePath: titlePath, context: context)
    }
    private func resolveOnExecutionLane(path: [Int], pid: Int32, context: MacOperationContext) -> MacAXPidResolution {
        guard !PersonOnlyWindows.isOwnProcess(pid) else { return .appGone }
        guard NSRunningApplication(processIdentifier: pid) != nil else { return .appGone }
        let appElement = AXUIElementCreateApplication(pid)
        guard let current = MacAXAttributeRead.copyElement(appElement, kAXFocusedWindowAttribute, context: context)
        else { return .appGone }
        return resolveDescendant(path: path, from: current, context: context)
    }
    public func windows(pid: Int32, requireList: Bool, context: MacOperationContext) throws -> [MacAXWindowRef] {
        let context = requireList ? context.with(\.attributeGaps, nil) : context
        return try MacAXExecutionLane.sync {
            Result { try MacAXAttributeRead.checked(context: context) { context in
                try windowsOnExecutionLane(pid: pid, requireList: requireList, context: context)
            } }
        }.get()
    }
    public func windowPresence(_ window: MacAXWindowRef, context: MacOperationContext) -> Bool? {
        MacAXExecutionLane.sync {
            let pid = window.identity.pid
            guard !PersonOnlyWindows.isOwnProcess(pid), let target = element(window.handle) else { return nil }
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
            if window.identity.closed(context: context) == true { return false }
            let appElement = AXUIElementCreateApplication(pid)
            guard let raw = MacAXAttributeRead.copyRaw(appElement, kAXWindowsAttribute, context: context),
                  CFGetTypeID(raw) == CFArrayGetTypeID() else { return nil }
            let elements = raw as! CFArray as [AnyObject]
            guard elements.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return nil }
            let listed = elements.map { $0 as! AXUIElement }
            let windows = MacAXWindowInventory.union(
                listed: listed,
                focused: MacAXAttributeRead.copyElement(appElement, kAXFocusedWindowAttribute, context: context),
                main: MacAXAttributeRead.copyElement(appElement, kAXMainWindowAttribute, context: context),
                equal: { CFEqual($0, $1) }
            )
            return windows.contains { CFEqual($0, target) } ? true : nil
        }
    }
    private func windowsOnExecutionLane(pid: Int32, requireList: Bool, context: MacOperationContext) throws -> [MacAXWindowRef] {
        guard !PersonOnlyWindows.isOwnProcess(pid) else { return [] }
        guard NSRunningApplication(processIdentifier: pid) != nil else { return [] }
        let windows = MacAXWindowInventory.read(pid: pid, requireList: requireList, context: context)
        return try windows.enumerated().map { index, window in
            MacAXWindowRef(
                handle: mint(window),
                identity: try MacAXAttributeRead.copyWindowIdentity(window, pid: pid, index: index, context: context)
            )
        }
    }
    public func focusedWindow(pid: Int32, context: MacOperationContext) -> MacAXWindowRef? {
        MacAXExecutionLane.sync {
            do { return try MacAXAttributeRead.checked(context: context) { context in try focusedWindowOnExecutionLane(pid: pid, context: context) } }
            catch { MacAXAttributeRead.failed(error, context: context); return nil }
        }
    }
    private func focusedWindowOnExecutionLane(pid: Int32, context: MacOperationContext) throws -> MacAXWindowRef? {
        guard !PersonOnlyWindows.isOwnProcess(pid) else { return nil }
        guard NSRunningApplication(processIdentifier: pid) != nil else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        guard let focused = MacAXAttributeRead.copyElement(appElement, kAXFocusedWindowAttribute, context: context) else { return nil }
        let windows = MacAXWindowInventory.union(
            listed: MacAXAttributeRead.copyElementArray(appElement, kAXWindowsAttribute, context: context),
            focused: focused,
            main: MacAXAttributeRead.copyElement(appElement, kAXMainWindowAttribute, context: context),
            equal: { CFEqual($0, $1) }
        )
        let index = windows.firstIndex(where: { CFEqual($0, focused) }) ?? 0
        return MacAXWindowRef(
            handle: mint(focused),
            identity: try MacAXAttributeRead.copyWindowIdentity(focused, pid: pid, index: index, context: context)
        )
    }
    public func resolve(path: [Int], inWindow window: MacAXWindowRef, readEnabled: Bool, context: MacOperationContext) -> MacAXPidResolution {
        MacAXExecutionLane.sync { resolveOnExecutionLane(path: path, inWindow: window, readEnabled: readEnabled, context: context) }
    }
    public func uniqueTarget(role: String, label: String, labelSource: String, inWindow window: MacAXWindowRef,
        context: MacOperationContext) throws -> MacAXActTarget? {
        return try MacAccessibilityReader.withReadBudget(context: context) { context in
            guard !PersonOnlyWindows.isOwnProcess(window.identity.pid),
                  NSRunningApplication(processIdentifier: window.identity.pid) != nil,
                  let root = element(window.handle),
                  ["title", "value", "descendant_text"].contains(labelSource) else { return nil }
            func descendantText(_ node: AXUIElement) throws -> String? {
                var budget = 3
                func walk(_ node: AXUIElement, depth: Int) throws -> String? {
                    guard depth < 2 else { return nil }
                    for child in try MacAccessibilityReader.childElements(in: node, searching: "the marked control's caption", context: context) {
                        guard budget > 0 else { return nil }
                        budget -= 1
                        let childRole = MacAXAttributeRead.copyString(child, kAXRoleAttribute, context: context) ?? ""
                        let names = MacAXAttributeRead.copyLabel(child, role: childRole, context: context)
                        guard !names.unreadable else { return nil }
                        if let text = names.identity
                            ?? MacAXAttributeRead.copyRaw(child, kAXValueAttribute, context: context)
                                .flatMap(SystemMacAXElementSource.stringifiedValue) {
                            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty { return trimmed }
                        }
                        if let deeper = try walk(child, depth: depth + 1) { return deeper }
                    }
                    return nil
                }
                return try walk(node, depth: 0)
            }
            func search(_ root: AXUIElement) throws -> AXUIElement? {
                var match: AXUIElement?
                for current in try MacAccessibilityReader.elements(in: root, searching: "a unique marked control", context: context) {
                    try Task.checkCancellation()
                    guard MacAXAttributeRead.prepare(current, context: context),
                          let currentRole = MacAXAttributeRead.copyString(current, kAXRoleAttribute, context: context) else { return nil }
                    if currentRole == role {
                        let currentLabel: String?
                        if labelSource == "title" {
                            currentLabel = MacAXAttributeRead.copyLabel(current, role: currentRole, context: context).identity
                        } else if labelSource == "descendant_text" {
                            let names = MacAXAttributeRead.copyLabel(current, role: currentRole, context: context)
                            let own = names.identity?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            if !names.unreadable, own.isEmpty { currentLabel = try descendantText(current) }
                            else { currentLabel = nil }
                        } else {
                            currentLabel = MacAXAttributeRead.copyRaw(current, kAXValueAttribute, context: context)
                                .flatMap(SystemMacAXElementSource.stringifiedValue)?
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        if currentLabel == label {
                            guard match == nil else { return nil }
                            match = current
                        }
                    }
                }
                try Task.checkCancellation()
                guard context.readDeadline.map({ Date() < $0 }) == true else {
                    throw MacAccessibilityReader.NativeReadFailure(
                        detail: """
                            Accessibility search for a unique marked control exhausted the shared reader time budget. Read this control again before \
                            acting.
                            """)
                }
                return match
            }
            return try search(root).flatMap { describe($0, context: context) }
        }
    }
    private func resolveOnExecutionLane(path: [Int], inWindow window: MacAXWindowRef, readEnabled: Bool,
                                        context: MacOperationContext) -> MacAXPidResolution {
        guard !PersonOnlyWindows.isOwnProcess(window.identity.pid) else { return .appGone }
        guard NSRunningApplication(processIdentifier: window.identity.pid) != nil else { return .appGone }
        guard let current = element(window.handle) else { return .windowGone }
        return resolveDescendant(path: path, from: current, readEnabled: readEnabled, context: context)
    }
    private func resolveDescendant(path: [Int], from root: AXUIElement, titlePath: [String]? = nil, readEnabled: Bool = true,
                                   context: MacOperationContext) -> MacAXPidResolution {
        do { return try MacAXAttributeRead.checked(context: context) { context in resolveCheckedDescendant(path: path, from: root, titlePath: titlePath,
            readEnabled: readEnabled, context: context) } }
        catch { return .unavailable(error.localizedDescription) }
    }
    private func resolveCheckedDescendant(path: [Int], from root: AXUIElement, titlePath: [String]?, readEnabled: Bool,
                                          context: MacOperationContext) -> MacAXPidResolution {
        var current = root
        var titles: [String] = []
        var menuItem: MacAXActTarget?
        for index in path {
            let children = MacAXAttributeRead.copyElementArray(current, kAXChildrenAttribute, context: context)
            guard index >= 0, index < children.count else { return .pathNotFound }
            current = children[index]
            if titlePath != nil {
                guard let hit = describe(current, context: context) else { return .menuPathDrifted }
                menuItem = hit
                if ["AXMenuBarItem", "AXMenuItem"].contains(hit.role),
                   let title = MacMenuBar.cleanTitle(hit.title ?? hit.value) { titles.append(title) }
                else if hit.role != "AXMenu" { return .menuPathDrifted }
            }
        }
        if let titlePath, titles.map(MacMenuBar.normalized) != titlePath.map(MacMenuBar.normalized) { return .menuPathDrifted }
        guard let described = menuItem ?? describe(current, readEnabled: readEnabled, context: context) else { return .pathNotFound }
        return .resolved(described)
    }
    public func perform(_ target: MacAXActTarget, action: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome {
        MacAXExecutionLane.sync { performOnExecutionLane(target, action: action, turn: turn, context: context) }
    }
    func recordMutationStatus(_ status: AXError, pid: pid_t, turn: Turn?, context: MacOperationContext) -> AXError {
        if status.reachedTheApp {
            turn?.macContinuation?.actionStarted()
            context.driver?.noteDelivered(to: pid)
            context.seat?.notePosted()
        }
        return status
    }
    func performAXAction(_ element: AXUIElement, action: String, pid: pid_t) -> AXError {
        PersonOnlyWindows.noteAgentMotor()
        let status = AXUIElementPerformAction(element, action as CFString)
        if status == .success, action == kAXRaiseAction { MacBodyNerve.shared.windowRaised(pid: pid) }
        return status
    }
    package func performNative(_ element: AXUIElement, action: String, turn: Turn, context: MacOperationContext) -> Result<AXError, MacNativeActionFailure> {
        MacAXExecutionLane.sync {
            var pid: pid_t = 0
            guard unsafe AXUIElementGetPid(element, &pid) == .success, pid > 0 else {
                return .failure(.evidence("The AX action target's process identity is unavailable; no action was attempted."))
            }
            guard !PersonOnlyWindows.isOwnProcess(pid) else { return .failure(.selfTarget) }
            if !["AXScrollUpByPage", "AXScrollDownByPage", "AXScrollLeftByPage", "AXScrollRightByPage", "AXScrollToVisible", kAXRaiseAction].contains(action),
               let refusal = MacAppActGate.elementRefusal(element, context: context) {
                MacAppActGate.admit(refusal, context: context)
                return .failure(.appPermission(refusal))
            }
            guard context.driver?.allowsAction(context: context) == true else { return .failure(.driver(MacAttentionSessionStore.driverRefusal(
                context: context))) }
            do { try SystemMacAXElementSource.ensureRenderer(element, refresh: true, context: context) }
            catch { return .failure(.renderer(error.localizedDescription)) }
            do {
                guard try MacAXAttributeRead.checkedEnabled(element, context: context) else {
                    return .failure(.evidence("The target is disabled. Read the app again before performing \(action)."))
                }
                guard try MacAXAttributeRead.copyActions(element, context: context).contains(action) else {
                    return .failure(.evidence("The target does not advertise \(action). Inspect this app's supported actions before continuing."))
                }
            } catch { return .failure(.evidence(error.localizedDescription)) }
            guard context.driver?.allowsAction(context: context) == true else { return .failure(.driver(MacAttentionSessionStore.driverRefusal(
                context: context))) }
            let status = performAXAction(element, action: action, pid: pid)
            return .success(recordMutationStatus(status, pid: pid, turn: turn, context: context))
        }
    }
    package func setNativeAttribute(_ element: AXUIElement, attribute: String, value: CFTypeRef, turn: Turn, context: MacOperationContext) -> Result<AXError,
        MacNativeActionFailure> {
        MacAXExecutionLane.sync {
            if let refusal = MacAppActGate.elementRefusal(element, context: context) {
                MacAppActGate.admit(refusal, context: context)
                return .failure(.appPermission(refusal))
            }
            guard context.driver?.allowsAction(context: context) == true else { return .failure(.driver(MacAttentionSessionStore.driverRefusal(
                context: context))) }
            do { try SystemMacAXElementSource.ensureRenderer(element, refresh: true, context: context) }
            catch { return .failure(.renderer(error.localizedDescription)) }
            if let restore = context.textRestore {
                guard attribute == kAXValueAttribute,
                      let current = MacAXAttributeRead.copyString(element, attribute, context: context),
                      current.utf8.elementsEqual(restore.written.utf8) else {
                    return .failure(.evidence("The field no longer holds the deed's exact write."))
                }
            }
            guard context.driver?.allowsAction(context: context) == true else { return .failure(.driver(MacAttentionSessionStore.driverRefusal(
                context: context))) }
            var pid: pid_t = 0
            _ = unsafe AXUIElementGetPid(element, &pid)
            PersonOnlyWindows.noteAgentMotor()
            return .success(recordMutationStatus(AXUIElementSetAttributeValue(element, attribute as CFString, value), pid: pid,
                turn: turn, context: context))
        }
    }
    private func actionOutcome(_ result: Result<AXError, MacNativeActionFailure>) -> MacAXActOutcome {
        switch result {
        case .success(.success): return .performed
        case .success(let status) where status.reachedTheApp:
            return MacAXActOutcome(status: .unanswered, emissionAttempted: true,
                cause: "The app was sent this and did not answer in time; only what is seen says whether it landed.",
                nativeCode: Int(status.rawValue))
        case .success(let status):
            return MacAXActOutcome(status: .failed, emissionAttempted: true,
                cause: "The native AX mutation returned \(status.rawValue); its effect is unknown.",
                nativeCode: Int(status.rawValue))
        case .failure(let failure):
            let remedy: JSONValue?
            if case .appPermission(let refusal) = failure { remedy = refusal.fields["remedy"] }
            else { remedy = nil }
            return MacAXActOutcome(status: .failed, emissionAttempted: false,
                cause: failure.localizedDescription, remedy: remedy)
        }
    }
    private func settableOutcome(_ element: AXUIElement, attribute: String, context: MacOperationContext) -> MacAXActOutcome? {
        guard context.driver?.allowsAction(context: context) == true else {
            return actionOutcome(.failure(.driver(MacAttentionSessionStore.driverRefusal(context: context))))
        }
        do { try SystemMacAXElementSource.ensureRenderer(element, refresh: true, context: context) }
        catch { return actionOutcome(.failure(.renderer(error.localizedDescription))) }
        guard context.driver?.allowsAction(context: context) == true,
              MacAXAttributeRead.prepareMessage(element, context: context) else {
            return actionOutcome(.failure(.evidence("The AX settable probe was stopped or exhausted its read budget.")))
        }
        var settable: DarwinBoolean = false
        let status = unsafe AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        guard status == .success else {
            return MacAXActOutcome(status: status == .attributeUnsupported ? .unsupported : .failed,
                emissionAttempted: false, cause: "Reading AX settable state for \(attribute) returned \(status.rawValue).",
                nativeCode: Int(status.rawValue))
        }
        return settable.boolValue ? nil : MacAXActOutcome(status: .unsupported, emissionAttempted: false,
            cause: "The target does not permit writing \(attribute).")
    }
    private func performOnExecutionLane(_ target: MacAXActTarget, action: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome {
        guard let element = element(target.handle) else { return .invalidTarget }
        return actionOutcome(performNative(element, action: action, turn: turn, context: context))
    }
    public func setValue(_ target: MacAXActTarget, value: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome {
        MacAXExecutionLane.sync { setValueOnExecutionLane(target, value: value, turn: turn, context: context) }
    }
    private func setValueOnExecutionLane(_ target: MacAXActTarget, value: String, turn: Turn, context: MacOperationContext) -> MacAXActOutcome {
        guard let element = element(target.handle) else { return .invalidTarget }
        if let refusal = settableOutcome(element, attribute: kAXValueAttribute, context: context) { return refusal }
        return actionOutcome(setNativeAttribute(element, attribute: kAXValueAttribute, value: value as CFTypeRef, turn: turn, context: context))
    }
    public func setFocused(_ target: MacAXActTarget, turn: Turn, context: MacOperationContext) -> MacAXActOutcome {
        MacAXExecutionLane.sync { setFocusedOnExecutionLane(target, turn: turn, context: context) }
    }
    public func menuShortcut(_ target: MacAXActTarget, context: MacOperationContext) -> (glyphs: String, chord: String)? {
        MacAXExecutionLane.sync {
            guard let element = element(target.handle),
                  let char = MacAXAttributeRead.copyString(element, kAXMenuItemCmdCharAttribute, context: context)?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  char.count == 1,
                  let number = MacAXAttributeRead.copyRaw(element, kAXMenuItemCmdModifiersAttribute, context: context) as? NSNumber else { return nil }
            let mods = number.intValue
            var glyphs = "", chord: [String] = []
            if mods & 4 != 0 { glyphs += "⌃"; chord.append("ctrl") }
            if mods & 2 != 0 { glyphs += "⌥"; chord.append("option") }
            if mods & 1 != 0 { glyphs += "⇧"; chord.append("shift") }
            if mods & 8 == 0 { glyphs += "⌘"; chord.insert("cmd", at: 0) }
            guard !chord.isEmpty else { return nil }
            return (glyphs + char.uppercased(), (chord + [char.lowercased()]).joined(separator: "+"))
        }
    }
    public func isFocusedElement(_ target: MacAXActTarget, pid: Int32, context: MacOperationContext) -> Bool {
        MacAXExecutionLane.sync {
            guard !PersonOnlyWindows.isOwnProcess(pid), let element = element(target.handle) else { return false }
            guard let focused = MacAXAttributeRead.copyElement(
                AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute
            , context: context) else { return false }
            var node = focused
            for _ in 0..<5 {
                if CFEqual(node, element) { return true }
                guard let parent = MacAXAttributeRead.copyElement(node, kAXParentAttribute, context: context) else { return false }
                node = parent
            }
            return false
        }
    }
    public func matchesTextInputTarget(_ focused: MacAXActTarget, target: MacAXActTarget, context: MacOperationContext) -> Bool {
        MacAXExecutionLane.sync {
            guard let focusedElement = element(focused.handle),
                  let targetElement = element(target.handle) else { return false }
            func isDescendant(_ child: AXUIElement, of ancestor: AXUIElement) -> Bool {
                var node = child
                for _ in 1..<5 {
                    guard let parent = MacAXAttributeRead.copyElement(node, kAXParentAttribute, context: context) else { return false }
                    if CFEqual(parent, ancestor) { return true }
                    node = parent
                }
                return false
            }
            return CFEqual(focusedElement, targetElement)
                || isDescendant(focusedElement, of: targetElement)
                || isDescendant(targetElement, of: focusedElement)
        }
    }
    public func elementAtPosition(x: Double, y: Double, pid: Int32, context: MacOperationContext) -> MacAXActTarget? {
        MacAXExecutionLane.sync {
            guard pid > 0, !PersonOnlyWindows.isOwnProcess(pid), x.isFinite, y.isFinite else { return nil }
            guard (try? SystemMacAXElementSource.ensureRenderer(AXUIElementCreateApplication(pid), refresh: true, context: context)) != nil else { return nil }
            var target: AXUIElement?
            guard unsafe AXUIElementCopyElementAtPosition(
                AXUIElementCreateApplication(pid), Float(x), Float(y), &target
            ) == .success, let target else { return nil }
            return describe(target, context: context)
        }
    }
    func target(_ item: MacDockItems.Item, context: MacOperationContext) -> MacAXActTarget? {
        MacAXExecutionLane.sync { describe(item.element, context: context) }
    }
    public func focusedElement(pid: Int32, context: MacOperationContext) -> MacAXActTarget? {
        MacAXExecutionLane.sync {
            guard !PersonOnlyWindows.isOwnProcess(pid),
                  let focused = MacAXAttributeRead.copyElement(
                    AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute
                  , context: context) else { return nil }
            return describe(focused, context: context)
        }
    }
    public func acceptsTextInput(_ target: MacAXActTarget, context: MacOperationContext) -> Bool {
        MacAXExecutionLane.sync {
            guard let element = element(target.handle), let current = describe(element, reusing: target.handle, context: context),
                  current.enabled == true, !MacActClosedLoop.isSecureField(role: current.role) else { return false }
            if MacActClosedLoop.canType(role: current.role)
                || MacAXAttributeRead.copyBool(element, "AXEditable", context: context) == true { return true }
            if MacAXAttributeRead.copyTextRange(element, context: context) != nil { return true }
            var settable: DarwinBoolean = false
            return unsafe AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success
                && settable.boolValue
        }
    }
    public func textInput(_ target: MacAXActTarget, context: MacOperationContext) -> MacAXTextInput? {
        MacAXExecutionLane.sync {
            guard let element = element(target.handle), let current = describe(element, reusing: target.handle, context: context),
                  current.enabled == true,
                  let rawValue = MacAXAttributeRead.copyRaw(element, kAXValueAttribute, context: context),
                  CFGetTypeID(rawValue) == CFStringGetTypeID(),
                  let range = MacAXAttributeRead.copyTextRange(element, context: context) else { return nil }
            let value = rawValue as! CFString as String
            guard range.location + range.length <= value.utf16.count else { return nil }
            return MacAXTextInput(target: current, value: value, selection: range)
        }
    }
    public func setSelectedTextRange(_ target: MacAXActTarget, range: NSRange, turn: Turn, context: MacOperationContext) -> MacAXActOutcome {
        MacAXExecutionLane.sync {
            guard let element = element(target.handle) else { return .invalidTarget }
            if let refusal = settableOutcome(element, attribute: kAXSelectedTextRangeAttribute, context: context) { return refusal }
            var selection = CFRange(location: range.location, length: range.length)
            guard let value = unsafe AXValueCreate(.cfRange, &selection) else {
                return MacAXActOutcome(status: .failed, emissionAttempted: false,
                    cause: "Could not construct the AX selection range.")
            }
            return actionOutcome(setNativeAttribute(element, attribute: kAXSelectedTextRangeAttribute, value: value, turn: turn, context: context))
        }
    }
    public func setSelectedText(_ target: MacAXActTarget, text: String, over read: MacAXTextInput, turn: Turn, context: MacOperationContext) -> MacAXActOutcome {
        MacAXExecutionLane.sync {
            guard let element = element(target.handle) else { return .invalidTarget }
            if let refusal = settableOutcome(element, attribute: kAXSelectedTextAttribute, context: context) { return refusal }
            guard let now = textInput(target, context: context), now.value == read.value, now.selection == read.selection else { return .moved }
            return actionOutcome(setNativeAttribute(element, attribute: kAXSelectedTextAttribute, value: text as CFTypeRef, turn: turn, context: context))
        }
    }
    private func setFocusedOnExecutionLane(_ target: MacAXActTarget, turn: Turn, context: MacOperationContext) -> MacAXActOutcome {
        guard let element = element(target.handle) else { return .invalidTarget }
        if let refusal = settableOutcome(element, attribute: kAXFocusedAttribute, context: context) { return refusal }
        return actionOutcome(setNativeAttribute(element, attribute: kAXFocusedAttribute, value: kCFBooleanTrue, turn: turn, context: context))
    }
    public func reread(_ target: MacAXActTarget, context: MacOperationContext) -> MacAXActTarget? {
        MacAXExecutionLane.sync { rereadOnExecutionLane(target, context: context) }
    }
    private func rereadOnExecutionLane(_ target: MacAXActTarget, context: MacOperationContext) -> MacAXActTarget? {
        guard let element = element(target.handle) else { return nil }
        return describe(element, reusing: target.handle, readEnabled: target.enabled != nil, context: context)
    }
    func describe(_ element: AXUIElement, reusing handle: Int? = nil, readEnabled: Bool = true,
                          context: MacOperationContext) -> MacAXActTarget? {
        do { return try MacAXAttributeRead.checked(context: context) { context in
            describeChecked(element, reusing: handle, readEnabled: readEnabled, context: context)
        } }
        catch { MacAXAttributeRead.failed(error, context: context); return nil }
    }
    private func describeChecked(_ element: AXUIElement, reusing handle: Int?, readEnabled: Bool,
                                 context: MacOperationContext) -> MacAXActTarget? {
        do { try SystemMacAXElementSource.ensureRenderer(element, refresh: true, context: context) }
        catch { nativeLog("AX target renderer preparation refused: %@", error.localizedDescription); return nil }
        let role: String, enabled: Bool?, actions: [String]
        do {
            role = try MacAXAttributeRead.checkedText(element, kAXRoleAttribute, context: context)
            enabled = readEnabled ? try MacAXAttributeRead.checkedEnabled(element, context: context) : nil
            guard !role.isEmpty else {
                MacAXAttributeRead.failed(MacAccessibilityReader.NativeReadFailure(
                    detail: "AX target evidence unavailable: the role is missing. Read this control again before acting."), context: context)
                return nil
            }
            actions = try MacAXAttributeRead.copyActions(element, context: context)
        } catch { MacAXAttributeRead.failed(error, context: context); return nil }
        return MacAXAttributeRead.collectingAttributeGaps(context: context) { _, context in
            let label = MacAXAttributeRead.copyLabel(element, role: role, context: context)
            return MacAXActTarget(
                handle: handle ?? mint(element),
                role: role,
                title: label.identity,
                value: MacAXAttributeRead.copyRaw(element, kAXValueAttribute, context: context).flatMap {
                    if CFGetTypeID($0) == CFStringGetTypeID() { return $0 as! CFString as String }
                    return SystemMacAXElementSource.stringifiedValue($0)
                },
                enabled: enabled,
                frame: label.frame,
                actions: actions
            )
        }
    }
}

extension AXError {
    package var reachedTheApp: Bool { self == .success || self == .cannotComplete }
}
