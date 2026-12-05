import CoreFoundation
import Foundation
import Synchronization
import Dispatch
import NativeAgentCore
import ApplicationServices
import AppKit
import Carbon
import PersistenceCore
import DeskCore
import CoreGraphics
import NativeAgentShared
import UserNotifications
import SenseCore
// Blueprint: | `SystemMacAXActSource+WindowActivation.swift` | `SystemMacAXActSource`: Window raise and activation observation off the AX lane |

extension SystemMacAXActSource {
    @concurrent public func raise(_ window: MacAXWindowRef, context: MacOperationContext) async -> MacAXActOutcome {
        // Clear diagnostics before every early return so a refusal cannot inherit another call's cause.
        setRaiseDiagnostic(nil)
        guard !PersonOnlyWindows.isOwnProcess(window.identity.pid) else { return .invalidTarget }
        guard let app = NSRunningApplication(processIdentifier: window.identity.pid) else {
            return .invalidTarget
        }
        if context.restoring == nil, isFrontAndFocused(app: app, window: window, context: context) { return .performed }
        let signals = context.restoring == nil ? MacWindowActivationSignals(pid: app.processIdentifier, observesWindow: true) : nil
        defer { signals?.stop() }
        if let failure = signals?.installationFailure {
            setRaiseDiagnostic(failure)
            return MacAXActOutcome(status: .failed, emissionAttempted: false, cause: failure)
        }
        // AXRaise orders the window inside its app; app activation is measured separately.
        let raiseStatus: AXError? = MacAXExecutionLane.sync {
            guard let element = element(window.handle) else { return nil }
            guard context.driver?.allowsEmission(context: context) == true else { return nil }
            do { try SystemMacAXElementSource.ensureRenderer(element, refresh: true, context: context) }
            catch { setRaiseDiagnostic(error.localizedDescription); return nil }
            guard context.driver?.allowsEmission(context: context) == true else { return nil }
            return performAXAction(element, action: kAXRaiseAction, pid: window.identity.pid)
        }
        guard let raiseStatus else { return .invalidTarget }

        let activation = await activateAndMeasure(app: app, window: window, signals: signals, context: context)
        if activation.status != .unverified { return activation }
        if context.restoring != nil, raiseStatus != .success {
            return MacAXActOutcome(status: .unverified, emissionAttempted: true,
                cause: "App activation was requested. AXRaise returned error \(raiseStatus.rawValue) for the prior window.",
                nativeCode: Int(raiseStatus.rawValue))
        }

        switch raiseStatus {
        case .success, .actionUnsupported, .attributeUnsupported:
            return activation
        default:
            let cause = "AXRaise returned AX error \(raiseStatus.rawValue); the exact window is not verified in front."
            setRaiseDiagnostic(cause)
            return MacAXActOutcome(status: .failed, emissionAttempted: true, cause: cause, nativeCode: Int(raiseStatus.rawValue))
        }
    }

    /// App-only activation can restore this app without self-AX; waits stay off the AX thread while inheriting driver authority.
    @concurrent public func activate(pid: Int32, context: MacOperationContext, restoring: Bool = false,
                                     observed: @Sendable ([String: JSONValue]) -> Void = { _ in }) async -> MacAXActOutcome {
        setRaiseDiagnostic(nil)
        guard let app = NSRunningApplication(processIdentifier: pid) else { return .invalidTarget }
        guard context.driver?.allowsEmission(context: context) == true else { return .failed }
        let signals = restoring ? nil : MacWindowActivationSignals(pid: pid, observesWindow: false)
        defer { signals?.stop() }
        if let failure = signals?.installationFailure {
            setRaiseDiagnostic(failure)
            return MacAXActOutcome(status: .failed, emissionAttempted: false, cause: failure)
        }
        let held = await MacBodyNerve.holding(pid: pid, context: context, expect: .activateOrRaise,
                                              restorationRequested: restoring ? { $0.status == .unverified } : nil, observed: observed) {
            await activateAndMeasure(app: app, window: nil, signals: signals, context: context)
        }
        return held.value
    }

    public var raiseDiagnostic: String? {
        state.withLock { $0.lastRaiseDiagnostic }
    }

    private func setRaiseDiagnostic(_ value: String?) {
        state.withLock { $0.lastRaiseDiagnostic = value }
    }

    private func activateAndMeasure(app: NSRunningApplication, window: MacAXWindowRef?, signals: MacWindowActivationSignals?,
                                    context: MacOperationContext) async -> MacAXActOutcome {
        // Confirm activation through the window server after each request; API success alone proves no foreground change.
        if signals != nil, isFrontAndFocused(app: app, window: window, context: context) { return .performed }
        let refusal: MacAXActOutcome? = MacAXExecutionLane.sync {
            guard context.driver?.allowsEmission(context: context) == true else {
                return MacAXActOutcome(status: .failed, emissionAttempted: window != nil,
                    cause: "Driver authority ended before the activation request was made.")
            }
            if window == nil {
                PersonOnlyWindows.noteAgentMotor()
                guard app.activate() else {
                    return MacAXActOutcome(status: .failed, emissionAttempted: true, cause: "macOS did not accept the activation request.")
                }
                return nil
            }
            return nil
        }
        if let refusal {
            setRaiseDiagnostic(refusal.cause)
            return refusal
        }
        if window != nil {
            guard let url = app.bundleURL else {
                return MacAXActOutcome(status: .failed, emissionAttempted: false, cause: "The app has no bundle for the workspace to bring forward.")
            }
            let (completion, report) = AsyncStream<MacAXActOutcome>.makeStream()
            DispatchQueue.main.async {
                guard context.restoring == nil || context.driver?.allowsEmission(context: context) == true else {
                    report.yield(.init(status: .failed, emissionAttempted: true, cause: "Driver authority ended before Workspace activation."))
                    report.finish()
                    return
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                configuration.addsToRecentItems = false
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                    if let error { report.yield(.init(status: .failed, emissionAttempted: true, cause: error.localizedDescription)) }
                    report.finish()
                }
            }
            if context.restoring != nil {
                for await failure in completion {
                    setRaiseDiagnostic(failure.cause)
                    return failure
                }
            }
        }
        if let signals, awaitFrontAndFocused(app: app, window: window, signals: signals, context: context) { return .performed }
        setRaiseDiagnostic(window == nil
            ? "Activation was requested; the app is not verified in front yet. Inspect it before another action."
            : "The raise was requested; the exact window is not verified in front yet (\(frontState(app: app, window: window, context: context))). "
                + "Inspect the app before another action.")
        return MacAXActOutcome(status: .unverified, emissionAttempted: true, cause: raiseDiagnostic)
    }

    /// Confirm front app and any supplied window against fresh AXFocusedWindow using CFEqual, never reference-handle equality, and that the window server
    /// has that app's window on top at the window's centre. App-only activation avoids AX entirely, including self-process restoration.
    private func isFrontAndFocused(app: NSRunningApplication, window: MacAXWindowRef?, context: MacOperationContext) -> Bool {
        MacAXExecutionLane.sync {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
            else { return false }
            guard let window else { return true }
            guard let element = element(window.handle) else { return false }
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            guard let focused = MacAXAttributeRead.copyElement(appElement, kAXFocusedWindowAttribute, context: context),
                  CFEqual(focused, element) else { return false }
            guard let frame = window.identity.frame else { return true }
            guard let top = SystemMacVisualObstructionProbe.topmost(in: SystemMacVisualObstructionProbe.windows(),
                x: frame.x + frame.w / 2, y: frame.y + frame.h / 2) else { return false }
            return top.ownerPID == app.processIdentifier && MacAXWindowIdentity.rectsMatch(top.frame, frame)
        }
    }

    private static func spaceTransitionCovers(_ window: MacAXWindowRef?) -> Bool {
        guard let frame = window?.identity.frame else { return false }
        return SystemMacVisualObstructionProbe.topmost(in: SystemMacVisualObstructionProbe.windows(),
            x: frame.x + frame.w / 2, y: frame.y + frame.h / 2)?.ownerName == "Dock"
    }

    private func frontState(app: NSRunningApplication, window: MacAXWindowRef?, context: MacOperationContext) -> String {
        let front = NSWorkspace.shared.frontmostApplication
        guard front?.processIdentifier == app.processIdentifier else { return "\(front?.localizedName ?? "another app") is in front" }
        guard let window else { return "in front" }
        let focused: Bool = MacAXExecutionLane.sync {
            guard let element = element(window.handle),
                  let focused = MacAXAttributeRead.copyElement(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute,
                      context: context) else { return false }
            return CFEqual(focused, element)
        }
        guard focused else { return "the app is in front but another of its windows has focus" }
        if let frame = window.identity.frame, !SystemMacVisualObstructionProbe.windows().contains(where: {
            $0.ownerPID == app.processIdentifier && MacAXWindowIdentity.rectsMatch($0.frame, frame)
        }) {
            return "the window is in another Space and macOS did not switch to it; a pointer cannot reach it there, an act by name can"
        }
        guard let frame = window.identity.frame,
              let top = SystemMacVisualObstructionProbe.topmost(in: SystemMacVisualObstructionProbe.windows(),
                  x: frame.x + frame.w / 2, y: frame.y + frame.h / 2) else { return "the window's centre has no window on top" }
        return "the window is focused but \(top.ownerName)'s window \(top.number) is on top at its centre"
    }

    /// Notifications wake confirmation off the AX lane; patience leaves an unverified request, never a claim that activation did not happen.
    private func awaitFrontAndFocused(app: NSRunningApplication, window: MacAXWindowRef?, signals: MacWindowActivationSignals,
                                      context: MacOperationContext) -> Bool {
        while !Task.isCancelled, !context.expired {
            if isFrontAndFocused(app: app, window: window, context: context) { return true }
            let quiet = Self.spaceTransitionCovers(window) ? 1.0 : 0.3
            if signals.wake.wait(timeout: DispatchTime.now() + quiet) == .timedOut { break }
        }
        return !Task.isCancelled && !context.expired && isFrontAndFocused(app: app, window: window, context: context)
    }

}

private struct MacWindowActivationSignals {
    let wake: DispatchSemaphore
    let effects: (any MacAXEffectObservation)?
    let activation: (any MacAXEffectObservation)?
    let installationFailure: String?
    let space: NSObjectProtocol

    init(pid: Int32, observesWindow: Bool) {
        let wake = DispatchSemaphore(value: 0)
        self.wake = wake
        space = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
            queue: nil) { _ in wake.signal() }
        effects = observesWindow ? SystemMacAXEffectObserverSource().install(pid: pid,
            kinds: [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification], onNotification: { _ in wake.signal() }) : nil
        activation = SystemMacAppActivationObserverSource().install(onActivation: { wake.signal() })
        installationFailure = activation == nil ? "App activation observation could not be installed; no activation was requested."
            : observesWindow && effects == nil ? "Focused-window observation could not be installed; no raise was requested." : nil
    }

    func stop() {
        effects?.stop()
        activation?.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(space)
    }
}
