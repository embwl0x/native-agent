import CoreFoundation
import Foundation
import Synchronization
import NativeAgentShared
import NativeAgentCore
import DeskCore
import PersistenceCore
import ApplicationServices
import AppKit
import CoreGraphics
import UserNotifications
// Blueprint: | `MacGoToFolder.swift` | The named act that points an open or save panel at a folder: the panel is known by its own folder control before the shortcut is sent, the Go-to-folder sheet is event-ordered and its field focused, and the folder and file name are read back together (`MacFilePanel.swift`); typing never does this |
extension MacControl {
    func filePanel(holding target: MacAXActTarget, context: MacOperationContext) -> MacFilePanel? {
        (accessibilityActSource(context: context) as? SystemMacAXActSource)?.element(target.handle).flatMap {
            MacFilePanel.holding($0, context: context)
        }
    }

    func folderAsked(_ request: MacActRequest, panel: MacFilePanel?) -> MacActGate<URL?> {
        guard request.verb == .goToFolder else { return .admitted(nil) }
        func refused(_ error: String, _ guidance: String) -> MacActGate<URL?> {
            .refused(injectionRefusal(action: "act", error: error, status: 409,
                extra: ["effects": .string("none"), "guidance": .string(guidance + " Nothing was sent.")]))
        }
        guard let panel, !panel.asks, panel.place != nil else {
            return refused("file_panel_unavailable", panel?.asks == true ? "The panel is asking a question first. Answer it, then go to the folder."
                : panel == nil ? "This is not in an open or save panel." : "This panel's own folder control can't be read, so where it points would not be known.")
        }
        let path = NativeAgentWorkspaceRoot.fileSpelling((request.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        var isDirectory: ObjCBool = false
        guard path.hasPrefix("/"), unsafe FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return refused("folder_missing",
                "There is no folder at \(MacActClosedLoop.receiptText(path) ?? "that path"). text is the folder alone; the file's name is typed into the name field.")
        }
        return .admitted(URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL)
    }

    func goToFolder(_ folder: URL, target: MacAXActTarget, window: MacAXWindowRef, pid: Int32,
                    handle: String, turn: Turn, context: MacOperationContext) async -> MacActPerformed {
        let inputStart = context.driver?.inputCount ?? 0
        var extra: [String: JSONValue] = [:]
        func result(_ error: String? = nil, guidance: String? = nil) -> MacActPerformed {
            extra["posted_events"] = .int(Int64((context.driver?.inputCount ?? inputStart) - inputStart))
            if let guidance { extra["guidance"] = .string(guidance) }
            return MacActPerformed(ok: error == nil, method: "go_to_folder", requestedAction: MacActVerb.goToFolder.rawValue, error: error,
                target: target, actedHandle: handle, extra: extra)
        }
        guard let source = accessibilityActSource(context: context) as? SystemMacAXActSource else {
            return result("save_panel_evidence_unavailable", guidance: "Going to a folder needs the native sheet and field observer. Nothing was typed.")
        }
        let openSignals = MacWaitSignals(effects: effectObserverSource, activation: defaultMacAppActivationObserverSource(), pid: pid)
        defer { openSignals.stop() }
        guard openSignals.isObserving else {
            return result("observer_unavailable", guidance: openSignals.installationFailure)
        }
        func send(_ plan: [MacHandStep], field: MacAXActTarget? = nil, holding path: String? = nil) async -> MacControlResult? {
            if let refusal = injectionPreconditions(action: "act", requiresSink: true, context: context) { return refusal }
            let execution = await executeHand(plan, action: "act", turn: turn, context: context) { step in
                guard step.keyEvent?.down == true else { return nil }
                guard self.actingPID(context: context) == pid,
                      field != nil || source.keyWindow(pid: pid, on: window, context: context)?.handle == window.handle,
                      field.map({ source.isFocusedElement($0, pid: pid, context: context) }) ?? true,
                      path == nil || field.flatMap({ source.textInput($0, context: context) })?.value == path else {
                    return self.injectionRefusal(action: "act", error: "save_panel_focus_moved")
                }
                return nil
            }
            return execution.refusal
        }
        func stoppedInput(_ refusal: MacControlResult) -> MacActPerformed {
            extra["input_receipt"] = refusal.output
            extra["input_error"] = refusal.error.map(JSONValue.string) ?? .null
            return result("save_panel_input_stopped", guidance: refusal.error)
        }
        let openPlan: [MacHandStep]
        let confirmPlan: [MacHandStep]
        let pathPlan: [MacHandStep]
        do {
            openPlan = try MacKeySyntax.parseChords("cmd+shift+g").flatMap(MacHandRepertoire.chord)
            confirmPlan = try MacKeySyntax.parseChords("return").flatMap(MacHandRepertoire.chord)
            pathPlan = MacHandRepertoire.type(text: try MacKeySyntax.validateText(folder.path))
        } catch { return result("invalid_save_panel_input", guidance: error.localizedDescription) }
        if let refusal = await send(openPlan) { return stoppedInput(refusal) }
        var field: MacAXActTarget?
        var evidenceError: String?
        let openContext = context.with(\.readDeadline, Date().addingTimeInterval(1))
        let opened = await macSettle("save_panel_sheet", signals: openSignals, patience: 0.4) {
            guard !Task.isCancelled, evidenceError == nil, openSignals.collector.saw(kAXSheetCreatedNotification),
                  self.actingPID(context: context) == pid,
                  let focused = source.focusedElement(pid: pid, context: context),
                  source.acceptsTextInput(focused, context: context) else { return false }
            do {
                guard try source.isGoToFolderField(focused, original: target, window: window, context: openContext) else { return false }
                field = focused
                return true
            } catch { evidenceError = error.localizedDescription; return false }
        }
        if let evidenceError { return result("ax_evidence_unavailable", guidance: evidenceError) }
        guard opened.isHeld, let field else {
            return result("folder_unverified",
                guidance: "The Go-to-folder sheet and its focused field are not observed yet. No path text was typed; inspect the panel.")
        }
        let fieldSource = MacSavePanelFieldSource(source: source, field: field, context: context)
        let fieldSignals = MacWaitSignals(effects: fieldSource, activation: defaultMacAppActivationObserverSource(), pid: pid)
        defer { fieldSignals.stop() }
        guard fieldSignals.isObserving else {
            return result("observer_unavailable", guidance: fieldSource.installationFailure)
        }
        func leftInSheet(_ guidance: String) -> MacActPerformed {
            extra["typed_path"] = MacActClosedLoop.receiptText(folder.path).map(JSONValue.string) ?? .null
            extra["effects_may_have_occurred"] = .bool(true)
            return result("folder_unverified", guidance: guidance)
        }
        let typedFrom = context.driver?.inputCount ?? 0
        if let refusal = await send(pathPlan, field: field) {
            guard (context.driver?.inputCount ?? 0) > typedFrom else { return stoppedInput(refusal) }
            extra["input_receipt"] = refusal.output
            extra["input_error"] = refusal.error.map(JSONValue.string) ?? .null
            return leftInSheet("Typing the path stopped partway, so part of it is in the Go-to-folder sheet, which is still open. Return was not pressed.")
        }
        let valueHeld = await macSettle("save_panel_path", signals: fieldSignals, patience: 0.25) {
            !Task.isCancelled && source.isFocusedElement(field, pid: pid, context: context)
                && source.textInput(field, context: context)?.value == folder.path
        }
        guard valueHeld.isHeld else {
            return leftInSheet("The path was typed into the Go-to-folder sheet, but the field was not read holding exactly it. "
                + "Return was not pressed, and the sheet is still open.")
        }
        if let refusal = await send(confirmPlan, field: field, holding: folder.path) {
            extra["input_receipt"] = refusal.output
            extra["input_error"] = refusal.error.map(JSONValue.string) ?? .null
            return leftInSheet("The path was typed into the Go-to-folder sheet, and Return was stopped, so the sheet may still be open. Inspect it.")
        }
        let closed = await macSettle("save_panel_sheet_closed", signals: fieldSignals, patience: 3) {
            fieldSignals.collector.saw(kAXUIElementDestroyedNotification) || !source.isFocusedElement(field, pid: pid, context: context)
        }
        guard closed.isHeld, !Task.isCancelled else {
            return leftInSheet("The path was typed and Return was sent; the Go-to-folder sheet has not been observed closing yet. Inspect the panel before saving.")
        }
        return result()
    }
}

extension SystemMacAXActSource {
    fileprivate func isGoToFolderField(_ field: MacAXActTarget, original: MacAXActTarget, window: MacAXWindowRef,
                                      context: MacOperationContext) throws -> Bool {
        try MacAXExecutionLane.sync {
            Result {
                try MacAXAttributeRead.checked(context: context) { context in
                    guard let focused = element(field.handle), let original = element(original.handle), let root = element(window.handle),
                          let sheet = try savePanelSheet(containing: focused, context: context) else { return false }
                    if let originalSheet = try savePanelSheet(containing: original, context: context), CFEqual(sheet, originalSheet) { return false }
                    return try savePanelAncestors(of: sheet, context: context).contains { CFEqual($0, root) }
                }
            }
        }.get()
    }
}

private func savePanelAncestors(of element: AXUIElement, context: MacOperationContext) throws -> [AXUIElement] {
    var ancestors: [AXUIElement] = []
    var current: AXUIElement? = element
    while let node = current, ancestors.count < MacAXLimits.hardMaxDepth {
        guard context.readDeadline.map({ Date() < $0 }) != false else {
            throw MacAccessibilityReader.NativeReadFailure(detail: "Reading the save panel's Accessibility parents ran out of time.")
        }
        ancestors.append(node)
        current = MacAXAttributeRead.copyElement(node, kAXParentAttribute, context: context)
        try context.evidence?.check()
    }
    return ancestors
}

private func savePanelSheet(containing element: AXUIElement, context: MacOperationContext) throws -> AXUIElement? {
    for node in try savePanelAncestors(of: element, context: context) {
        let role = MacAXAttributeRead.copyString(node, kAXRoleAttribute, context: context)
        try context.evidence?.check()
        if role == kAXSheetRole { return node }
    }
    return nil
}

private final class MacSavePanelFieldSource: MacAXEffectObserverSource {
    let source: SystemMacAXActSource
    let field: MacAXActTarget
    let context: MacOperationContext
    private let failure = Mutex<String?>(nil)

    init(source: SystemMacAXActSource, field: MacAXActTarget, context: MacOperationContext) {
        self.source = source
        self.field = field
        self.context = context
    }

    var installationFailure: String? { failure.withLock { $0 } }

    func install(pid: Int32, kinds _: [String],
                 onNotification: @escaping @Sendable (MacAXEffectNotification) -> Void) -> (any MacAXEffectObservation)? {
        MacAXExecutionLane.sync {
            do {
                return try MacAXAttributeRead.checked(context: context) { context -> (any MacAXEffectObservation)? in
                    guard let field = source.element(field.handle) else {
                        throw MacAccessibilityReader.NativeReadFailure(
                            detail: "The save-panel field no longer resolves; observation was not installed.")
                    }
                    guard let sheet = try savePanelSheet(containing: field, context: context) else {
                        throw MacAccessibilityReader.NativeReadFailure(
                            detail: "The save-panel field has no AXSheet ancestor; observation was not installed.")
                    }
                    let callback = MacSavePanelCallback(onNotification)
                    let refcon = unsafe Unmanaged.passRetained(callback).toOpaque()
                    let observation = unsafe MacSavePanelFieldObservation(refcon: refcon)
                    for (element, kind) in [(field, kAXValueChangedNotification), (sheet, kAXUIElementDestroyedNotification)] {
                        var owner: pid_t = 0
                        if unsafe AXUIElementGetPid(element, &owner) != .success { owner = pid }
                        var observer = observation.observer(for: owner)
                        if observer == nil {
                            let status = unsafe AXObserverCreate(owner, { _, _, kind, refcon in
                                guard let refcon = unsafe refcon else { return }
                                let callback = unsafe Unmanaged<MacSavePanelCallback>.fromOpaque(refcon).takeUnretainedValue()
                                callback.receive(MacAXEffectNotification(kind: kind as String, at: Date()))
                            }, &observer)
                            guard status == .success, let created = observer else {
                                observation.stop()
                                throw MacAccessibilityReader.NativeReadFailure(
                                    detail: "Save-panel AXObserverCreate did not produce an observer (AX status \(status.rawValue)).")
                            }
                            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(created), .defaultMode)
                            observation.keep(created, for: owner)
                        }
                        guard let observer else { continue }
                        let status = unsafe AXObserverAddNotification(observer, element, kind as CFString, refcon)
                        guard status == .success else {
                            observation.stop()
                            throw MacAccessibilityReader.NativeReadFailure(
                                detail: "Save-panel observation of \(kind) could not be registered (AX error \(status.rawValue)).")
                        }
                        observation.registered(observer, element, kind)
                    }
                    return observation
                }
            } catch {
                failure.withLock { $0 = error.localizedDescription }
                MacAXAttributeRead.failed(error, context: context)
                return nil
            }
        }
    }
}

private final class MacSavePanelCallback: Sendable {
    let receive: @Sendable (MacAXEffectNotification) -> Void
    init(_ receive: @escaping @Sendable (MacAXEffectNotification) -> Void) { self.receive = receive }
}

private final class MacSavePanelFieldObservation: MacAXEffectObservation {
    @safe private struct Registration: @unchecked Sendable {
        var observers: [pid_t: AXObserver] = [:]
        var registrations: [(AXObserver, AXUIElement, String)] = []
        var refcon: UnsafeMutableRawPointer?
    }
    private let registration: Mutex<Registration>

    init(refcon: UnsafeMutableRawPointer) { registration = Mutex(unsafe Registration(refcon: refcon)) }

    func observer(for pid: pid_t) -> AXObserver? { registration.withLock { $0.observers[pid] } }
    func keep(_ observer: AXObserver, for pid: pid_t) { registration.withLock { $0.observers[pid] = observer } }
    func registered(_ observer: AXObserver, _ element: AXUIElement, _ kind: String) {
        registration.withLock { $0.registrations.append((observer, element, kind)) }
    }

    func stop() {
        MacAXExecutionLane.sync {
            registration.withLock { state in
                guard let refcon = unsafe state.refcon else { return }
                for (observer, element, kind) in state.registrations { AXObserverRemoveNotification(observer, element, kind as CFString) }
                for observer in state.observers.values {
                    CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
                }
                unsafe Unmanaged<MacSavePanelCallback>.fromOpaque(refcon).release()
                state = Registration()
            }
        }
    }

    deinit { stop() }
}
