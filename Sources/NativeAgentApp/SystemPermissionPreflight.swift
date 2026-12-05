import CoreFoundation
import BodyRuntime
import Foundation
import AppKit
import ApplicationServices
import CoreBluetooth
import CoreGraphics
import EventKit
import Contacts
import AVFoundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import Photos
import PersistenceCore
import UserNotifications
// Blueprint: | `SystemPermissionPreflight.swift` | Shared consent; scoped failures, activation and Bluetooth event waits, checked cleanup |

extension SystemPermissionPreflight {
    @MainActor
    static func requestMacOSAccess(
        _ ids: [String], mode: InlineInteraction.AccessMode? = nil, passed: Set<String> = []
    ) async throws -> [String] {
        let order = frictionOrder(ids)
        var lines: [String] = []
        var checked = false
        // The user is checked once, before the first ask: after a macOS prompt closes, the app is not yet back in front.
        func absent() -> String? {
            guard !Task.isCancelled else { return "The macOS permission request was interrupted." }
            guard !checked else { return nil }
            checked = true
            return activationProblem()
        }
        for id in order {
            guard let gate = cardSettingsCapability(id), await asksInPlace(id, gate: gate) else { continue }
            if let problem = absent() { return lines + [problem] }
            do { try await askInPlace(id, gate: gate, mode: mode) }
            catch { lines.append("\(InlineInteractionRegistry.macCapabilityDisplayName(id)) could not be asked: \(error.localizedDescription)") }
            guard !Task.isCancelled else { return lines + ["The macOS permission request was interrupted; its grant is unconfirmed."] }
        }
        for id in order where !passed.contains(id) {
            guard let gate = cardSettingsCapability(id), let waiting = await cardBlockReason([id], mode: mode) else { continue }
            if let problem = absent() { return lines + [problem] }
            register(gate)
            // The pane opens and the walk waits for the user's return; it posts no change of its own, so only their return goes on.
            return lines + [waiting] + ((await openSettings(gate, registered: true)).map { [$0] } ?? [])
        }
        NotificationCenter.default.post(MacIntegrationPermissionStore.DidChange.preflightCompleted)
        return lines
    }

    @MainActor
    private static func asksInPlace(_ id: String, gate: SystemPermissionCapability) async -> Bool {
        if let bundleID = AppleScriptExecution.automationTarget(id) {
            // Not asked yet, or not readable while the app is stopped: the ask opens the app and macOS asks.
            guard case .object(let probe) = await AppleScriptExecution.automationPermission(bundleID: bundleID) else { return true }
            return probe["code"] == .int(-1744) || probe["code"] == .int(-600)
        }
        guard !keptInSettings.contains(gate) else { return false }
        if gate == .notifications { return await NativeAgentNotifications.notificationSettings().authorizationStatus == .notDetermined }
        return status(gate) == .notDetermined
    }

    @MainActor
    private static func askInPlace(_ id: String, gate: SystemPermissionCapability, mode: InlineInteraction.AccessMode?) async throws {
        if let bundleID = AppleScriptExecution.automationTarget(id) {
            let result = await AppleScriptExecution.automationPermission(bundleID: bundleID, ask: true)
            if result.objectValue?["state"] == .string("unavailable") {
                throw ToolFailureError(try result.serialize(pretty: false), effects: .none)
            }
            return
        }
        switch gate {
        case .notifications:
            if let error = await NativeAgentNotifications.requestAuthorizationError() { throw ToolFailureError(error, effects: .none) }
        case .calendars where mode == .write:
            _ = try await LocalPIMConnectorActions.requestCalendarWriteAccessIfNeeded(store: EKEventStore())
        case .calendars: _ = try await LocalPIMConnectorActions.requestCalendarAccess()
        case .reminders: _ = try await LocalPIMConnectorActions.requestReminderAccess()
        case .contacts: _ = try await CNContactStore().requestAccess(for: .contacts)
        case .speechRecognition: _ = await requestSpeechRecognitionIfNotDetermined()
        case .location: MacLocationReader.requestAuthorization()
        case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
        case .photos: _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .bluetooth:
            if let unresolved = await BluetoothPrompt.ask() { throw ToolFailureError(unresolved, effects: .none) }
        default: break
        }
    }

    /// Put NativeAgent's switch in the pane the walk opens: the pane lists only apps that asked.
    @MainActor
    private static func register(_ gate: SystemPermissionCapability) {
        switch gate {
        case .accessibility: registerForAccessibility()
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        case .inputMonitoring: _ = CGRequestListenEventAccess()
        case .fullDiskAccess: NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        default: break
        }
    }

    @MainActor
    private static func activationProblem() -> String? {
        guard !NSApp.isActive else { return nil }
        let own = Bundle.main.bundleURL.standardizedFileURL.path
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier == ProcessInfo.processInfo.processIdentifier
            || front.bundleURL.map({ ($0.standardizedFileURL.path + "/").hasPrefix(own + "/") }) == true {
            return nil
        }
        return "NativeAgent is not in front, so macOS would show its permission request behind your work. "
            + "Bring NativeAgent to the front and allow again."
    }

    /// The Accessibility list shows only apps that asked, so asking first gives the user NativeAgent's switch in the pane.
    @MainActor
    private static func registerForAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Keep a failed handoff visible in Settings instead of implying the request ran. Accessibility registers before its pane opens unless the caller
    /// just asked for it.
    @MainActor
    static func openSettings(_ capability: SystemPermissionCapability, registered: Bool = false) async -> String? {
        guard !Task.isCancelled else { return "The macOS permission request was interrupted." }
        if capability == .accessibility, !registered { registerForAccessibility() }
        guard let url = settingsURL(for: capability) else {
            return "NativeAgent could not find a System Settings privacy pane for \(capability.displayName)."
        }
        guard NSWorkspace.shared.open(url) else {
            return """
                NativeAgent could not open System Settings → Privacy & Security → \(capability.displayName). Open System Settings \
                manually, enable NativeAgent, then return here and refresh.
                """
        }
        do {
            guard let model = ApplicationLifetime.shared.appModel else { throw FaceWireError.disconnected }
            try await SettingsDock.shared.show(for: capability, face: BodyFacePresentation.current(model: model))
        } catch { return "System Settings opened, but its NativeAgent guidance could not open: " + error.localizedDescription }
        return nil
    }

}

/// Bluetooth prompts on central-manager creation; its state supplies the answer, not a request callback.
@MainActor
private final class BluetoothPrompt: NSObject, @preconcurrency CBCentralManagerDelegate {
    private var manager: CBCentralManager?
    private let answered = ScopedWaiter()

    static func ask() async -> String? {
        let prompt = BluetoothPrompt()
        prompt.manager = CBCentralManager(delegate: prompt, queue: .main)
        let done = prompt.answered
        defer {
            prompt.manager?.delegate = nil
            prompt.manager = nil
        }
        await done.park()
        if Task.isCancelled { return "The Bluetooth permission wait was interrupted; macOS has not confirmed an answer." }
        guard CBManager.authorization != .notDetermined else {
            return "The Bluetooth permission wait ended without a macOS answer; access remains unconfirmed."
        }
        return nil
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard CBManager.authorization != .notDetermined else { return }
        answered.resume()
    }
}
