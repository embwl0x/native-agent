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
// Blueprint: | `SystemPermissionPreflight.swift` | Shared consent; scoped failures, activation and Bluetooth event waits, checked cleanup |

extension SystemPermissionPreflight {
    @MainActor
    static func requestMacOSAccess(
        _ ids: [String], mode: InlineInteraction.AccessMode?, passed: Set<String>, setup: Bool
    ) async throws -> PermissionStep {
        let order = frictionOrder(ids).filter { !passed.contains($0) }
        var answered = passed
        var pane: (id: String, gate: SystemPermissionCapability)?
        var issues: [String] = []
        for (id, reading) in await cardReadings(order, mode: mode) where reading.status != .granted {
            let gate = reading.capability
            guard reading.canPrompt else {
                if reading.status == .restricted || (setup && !keptInSettings.contains(gate)) {
                    answered.insert(id)
                } else if pane == nil { pane = (id, gate) }
                continue
            }
            try Task.checkCancellation()
            if let problem = activationProblem() { throw ToolFailureError(problem, effects: .none) }
            do { try await askInPlace(id, gate: gate, mode: mode) }
            catch { issues.append("I couldn't ask for " + InlineInteractionRegistry.macCapabilityDisplayName(id) + ". " + error.localizedDescription) }
            answered.insert(id)
            NotificationCenter.default.post(MacIntegrationPermissionStore.DidChange.preflightCompleted)
        }
        try Task.checkCancellation()
        if !issues.isEmpty {
            let failure = ToolFailureError(issues.joined(separator: "\n"), effects: .unknown)
            guard setup, let model = ApplicationLifetime.shared.appModel else { throw failure }
            model.setFailureStatus(failure.localizedDescription, cause: failure)
        }
        if let pane {
            if let problem = activationProblem() { throw ToolFailureError(problem, effects: .none) }
            register(pane.gate)
            if let issue = await openSettings(pane.gate, registered: true) { throw ToolFailureError(issue, effects: .unknown) }
        } else {
            NotificationCenter.default.post(MacIntegrationPermissionStore.DidChange.preflightCompleted)
        }
        return (answered, pane?.id)
    }

    @MainActor
    private static func askInPlace(_ id: String, gate: SystemPermissionCapability, mode: InlineInteraction.AccessMode?) async throws {
        if let bundleID = AppleScriptExecution.automationTarget(id) {
            let result = await AppleScriptExecution.automationPermission(bundleID: bundleID, ask: true)
            if result.objectValue?["state"] == .string("unavailable") {
                throw ToolFailureError("Check that the app opens on this Mac.", effects: .none)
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
        case .location: await MacLocationReader.requestAuthorization()
        case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
        case .photos: _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .bluetooth:
            if let unresolved = await BluetoothPrompt.ask() { throw ToolFailureError(unresolved, effects: .none) }
        default: break
        }
    }

    @MainActor
    private static func register(_ gate: SystemPermissionCapability) {
        switch gate {
        case .accessibility: registerForAccessibility()
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        case .inputMonitoring: _ = CGRequestListenEventAccess()
        default: break
        }
    }

    @MainActor
    static func activationProblem() -> String? {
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

    @MainActor
    private static func registerForAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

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
            SettingsDock.shared.show(for: capability, face: try BodyFacePresentation.current(model: model))
        } catch { return "System Settings opened, but its NativeAgent guidance could not open: " + error.localizedDescription }
        return nil
    }

}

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
