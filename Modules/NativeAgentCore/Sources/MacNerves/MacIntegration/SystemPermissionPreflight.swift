import Foundation
import Darwin
import Synchronization
import NativeAgentShared
import NativeAgentCore
import Speech
import AVFoundation
import ApplicationServices
import CoreBluetooth
import CoreGraphics
import CoreLocation
import EventKit
import Contacts
import OSLog
import PersistenceCore
import Photos
import UserNotifications
// Blueprint: | `SystemPermissionPreflight.swift` | Observed OS grants and request admission for permission cards |

public enum SystemPermissionStatus: String, Sendable {
    case granted
    case denied
    case restricted
    case notDetermined
    case unknown
}

public struct SystemPermissionSnapshot: Sendable, Equatable {
    public let capability: SystemPermissionCapability
    public let status: SystemPermissionStatus
    public let detail: String
    public let appClosed: Bool
    public let limit: String?

    public var needsRestart: Bool {
        status == .granted && SystemPermissionPreflight.appliesAtLaunch.contains(capability)
            && !SystemPermissionPreflight.grantedAtLaunch.contains(capability)
    }

    public var canPrompt: Bool {
        appClosed || (status == .notDetermined && !SystemPermissionPreflight.keptInSettings.contains(capability))
    }

    public init(capability: SystemPermissionCapability, status: SystemPermissionStatus, detail: String = "", appClosed: Bool = false, limit: String? = nil) {
        self.capability = capability
        self.status = status
        self.detail = detail
        self.appClosed = appClosed
        self.limit = limit
    }
}

public enum SystemPermissionPreflight {
    private static let logger = Logger(subsystem: "com.nativeagent.app", category: "permission-preflight")

    public typealias SpeechAuthorizationRequest = @Sendable (
        @escaping @Sendable (SFSpeechRecognizerAuthorizationStatus) -> Void
    ) -> Void

    public static let settingsPanePrefix = "x-apple.systempreferences:com.apple.preference.security?"

    public static func settingsURL(for capability: SystemPermissionCapability) -> URL? {
        if capability == .notifications {
            return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        }
        guard let anchor = capability.settingsAnchor else { return nil }
        return URL(string: settingsPanePrefix + anchor)
    }

    public static let appliesAtLaunch: Set<SystemPermissionCapability> =
        [.fullDiskAccess, .screenRecording, .inputMonitoring]

    public static let grantedAtLaunch = Set(appliesAtLaunch.filter(heldByThisProcess))

    static func heldByThisProcess(_ capability: SystemPermissionCapability) -> Bool {
        switch capability {
        case .screenRecording: CGPreflightScreenCaptureAccess()
        case .inputMonitoring: CGPreflightListenEventAccess()
        default: status(capability) == .granted
        }
    }

    static let grantProbeArgument = "--nativeagent-grant-probe"
    private static let grantProbeExecutable = Mutex<String?>(nil)

    public static func runGrantProbeIfRequested() -> Bool {
        guard CommandLine.arguments.dropFirst().first == grantProbeArgument else {
            grantProbeExecutable.withLock { $0 = Bundle.main.executablePath }
            return false
        }
        let held = [SystemPermissionCapability.screenRecording, .inputMonitoring].filter(heldByThisProcess).map(\.rawValue)
        FileHandle.standardOutput.write(Data(held.joined(separator: "\n").utf8))
        return true
    }

    @concurrent private static func nextLaunchHeld() async -> Set<SystemPermissionCapability>? {
        guard let executable = grantProbeExecutable.withLock({ $0 }) else { return nil }
        let result: ProcessRunResult
        do {
            result = try await ProcessExecution().run(
                executable: executable,
                arguments: [grantProbeArgument],
                currentDirectory: nil,
                environment: ManagedProcess.agentEnvironment(),
                standardInput: nil,
                timeoutSeconds: 10
            )
        } catch is CancellationError {
            return nil
        } catch is ProcessRunCancellation {
            return nil
        } catch {
            logger.error("Grant probe failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        if result.timedOut {
            logger.error("The next-launch grant probe did not answer within 10 seconds.")
            return nil
        }
        guard result.exitCode == 0, !result.stdoutTruncated else { return nil }
        let names = Set(result.stdout.split(separator: "\n").map(String.init))
        return Set([SystemPermissionCapability.screenRecording, .inputMonitoring].filter { names.contains($0.rawValue) })
    }

    private static func nextLaunchStatus(
        _ capability: SystemPermissionCapability,
        cached: inout Set<SystemPermissionCapability>??
    ) async -> SystemPermissionStatus {
        if heldByThisProcess(capability) { return .granted }
        if grantedAtLaunch.contains(capability) { return .denied }
        let held: Set<SystemPermissionCapability>?
        if let existing = cached {
            held = existing
        } else {
            let fresh = await nextLaunchHeld()
            cached = .some(fresh)
            held = fresh
        }
        guard let held else { return .unknown }
        return held.contains(capability) ? .granted : .denied
    }

    public static func cardSettingsCapability(_ id: String) -> SystemPermissionCapability? {
        if id.hasPrefix("privacy:") {
            let capability = SystemPermissionCapability(rawValue: String(id.dropFirst(8)))
            return capability == .automation ? nil : capability
        }
        if AppleScriptExecution.automationTarget(id) != nil { return .automation }
        switch id {
        case "calendar": return .calendars
        case "reminders": return .reminders
        case "contacts": return .contacts
        case "accessibility": return .accessibility
        case "location": return .location
        case "screen_capture", "screen_recording": return .screenRecording
        case "input_monitoring": return .inputMonitoring
        case "full_disk_access", "messages": return .fullDiskAccess
        case "speech_recognition": return .speechRecognition
        case "microphone": return .microphone
        case "notifications", "notify_mac": return .notifications
        case "bluetooth": return .bluetooth
        case "camera": return .camera
        case "photos": return .photos
        default: return nil
        }
    }

    public static let keptInSettings: Set<SystemPermissionCapability> = [.accessibility, .screenRecording, .inputMonitoring, .fullDiskAccess]

    public static func cardSettingsInstructions(_ ids: [String]) -> [String] {
        var seen: Set<SystemPermissionCapability> = []
        return ids.compactMap { id in
            guard let pane = cardSettingsCapability(id), keptInSettings.contains(pane), seen.insert(pane).inserted else { return nil }
            return pane == .fullDiskAccess
                ? "For \(pane.displayName), drag NativeAgent into the list that opens, then turn it on."
                : "For \(pane.displayName), turn on NativeAgent in the pane that opens."
        }
    }

    public static func grantTarget(_ id: String) -> String? {
        guard let capability = cardSettingsCapability(id) else { return nil }
        return AppleScriptExecution.automationTarget(id).map { "applescript:" + $0 } ?? "privacy:" + capability.rawValue
    }

    public static func remedy(_ id: String, mode: InlineInteraction.AccessMode? = nil) -> JSONValue? {
        guard let capability = cardSettingsCapability(id), let target = grantTarget(id) else { return nil }
        let name = AppleScriptExecution.automationTarget(id).map { "Automation for " + $0 } ?? capability.displayName
        return MacFourVerbsReply.permissionRemedy(target, name: name, mode: mode)
    }


    @concurrent public static func snapshot(_ capability: SystemPermissionCapability) async -> SystemPermissionSnapshot {
        if capability == .fullDiskAccess { return fullDiskAccessSnapshot() }
        return SystemPermissionSnapshot(capability: capability, status: await statusAsync(capability))
    }

    @concurrent public static func statusAsync(_ capability: SystemPermissionCapability) async -> SystemPermissionStatus {
        var cached: Set<SystemPermissionCapability>??
        return await statusAsync(capability, cached: &cached)
    }

    private static func statusAsync(
        _ capability: SystemPermissionCapability,
        cached: inout Set<SystemPermissionCapability>??
    ) async -> SystemPermissionStatus {
        switch capability {
        case .screenRecording, .inputMonitoring:
            return await nextLaunchStatus(capability, cached: &cached)
        default:
            return status(capability)
        }
    }

    private static func speechStatus(_ status: SFSpeechRecognizerAuthorizationStatus) -> SystemPermissionStatus {
        switch status {
        case .authorized: .granted
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }

    public static func status(_ capability: SystemPermissionCapability) -> SystemPermissionStatus {
        switch capability {
        case .speechRecognition:
            return speechStatus(SFSpeechRecognizer.authorizationStatus())
        case .microphone, .camera:
            switch AVCaptureDevice.authorizationStatus(for: capability == .camera ? .video : .audio) {
            case .authorized: return .granted
            case .denied: return .denied
            case .restricted: return .restricted
            case .notDetermined: return .notDetermined
            @unknown default: return .unknown
            }
        case .bluetooth:
            switch CBManager.authorization {
            case .allowedAlways: return .granted
            case .denied: return .denied
            case .restricted: return .restricted
            case .notDetermined: return .notDetermined
            @unknown default: return .unknown
            }
        case .photos: return photosAuthorization().status
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied
        case .location:
            guard CLLocationManager.locationServicesEnabled() else { return .denied }
            switch MacLocationReader.authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse: return .granted
            case .denied: return .denied
            case .restricted: return .restricted
            case .notDetermined: return .notDetermined
            @unknown default: return .unknown
            }
        case .fullDiskAccess:
            return fullDiskAccessSnapshot().status
        case .screenRecording, .inputMonitoring:
            if heldByThisProcess(capability) { return .granted }
            return grantedAtLaunch.contains(capability) ? .denied : .unknown
        case .calendars:
            return mapEKStatus(EKEventStore.authorizationStatus(for: .event))
        case .reminders:
            return mapEKStatus(EKEventStore.authorizationStatus(for: .reminder))
        case .contacts:
            return contactsAuthorization().grant
        case .automation, .notifications:
            return .unknown
        }
    }

    static func contactsAuthorization() -> (grant: SystemPermissionStatus, limited: Bool) {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: return (.granted, false)
        case .limited: return (.granted, true)
        case .denied: return (.denied, false)
        case .restricted: return (.restricted, false)
        case .notDetermined: return (.notDetermined, false)
        @unknown default: return (.unknown, false)
        }
    }

    public static func fullDiskAccessSnapshot() -> SystemPermissionSnapshot {
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages").path
        guard let directory = unsafe opendir(path) else {
            let code = errno
            let denied = code == EACCES || code == EPERM
            let detail = "Full Disk Access probe at \(path) failed (POSIX \(code)): \(unsafe String(cString: strerror(code)))."
            logger.error("\(detail, privacy: .public)")
            return SystemPermissionSnapshot(capability: .fullDiskAccess, status: denied ? .denied : .unknown, detail: detail)
        }
        unsafe closedir(directory)
        return SystemPermissionSnapshot(capability: .fullDiskAccess, status: .granted)
    }

    private static func mapEKStatus(_ status: EKAuthorizationStatus) -> SystemPermissionStatus {
        switch status {
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        case .fullAccess: return .granted
        case .writeOnly:
            return .denied
        @unknown default: return .unknown
        }
    }

    public static func warningSummary(for snapshot: SystemPermissionSnapshot) -> String {
        let name = snapshot.capability.displayName
        if snapshot.status == .unknown, !snapshot.detail.isEmpty { return snapshot.detail }
        switch snapshot.status {
        case .notDetermined, .denied:
            return "NativeAgent needs \(name). Allow it on the permission card."
        case .restricted:
            return "\(name) is restricted by this Mac's administrator. Ask them to allow NativeAgent."
        case .unknown:
            return "macOS hasn't confirmed \(name)."
        case .granted:
            return "\(name): \(snapshot.status.rawValue)."
        }
    }


    public nonisolated static func awaitSpeechAuthorization(
        using request: SpeechAuthorizationRequest = { completion in
            SFSpeechRecognizer.requestAuthorization(completion)
        }
    ) async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            request { status in
                continuation.resume(returning: status)
            }
        }
    }

    @MainActor
    public static func requestSpeechRecognitionIfNotDetermined() async -> SystemPermissionStatus {
        let current = status(.speechRecognition)
        guard current == .notDetermined else {
            logger.info(
                "speech-recognition preflight: already resolved (\(current.rawValue, privacy: .public)); no prompt fired"
            )
            return current
        }
        let mapped = speechStatus(await awaitSpeechAuthorization())
        logger.info(
            "speech-recognition preflight: prompt resolved \(mapped.rawValue, privacy: .public)"
        )
        return mapped
    }
}


extension SystemPermissionPreflight {
    @concurrent public static func cardBlockReason(
        _ ids: [String], mode: InlineInteraction.AccessMode?, requiresLaunch: Bool = false
    ) async -> String? {
        cardBlockReason(await cardReadings(ids, mode: mode, throughFirstDenial: true), requiresLaunch: requiresLaunch)
    }

    public static func cardBlockReason(_ readings: [(id: String, reading: SystemPermissionSnapshot)], requiresLaunch: Bool) -> String? {
        for (_, reading) in readings {
            let gate = reading.capability
            if reading.status == .granted {
                if requiresLaunch && reading.needsRestart {
                    return "\(gate.displayName) is on, and it takes effect after I restart: use Restart on this card."
                }
                continue
            }
            if reading.status == .restricted { return warningSummary(for: reading) }
            if reading.status == .unknown { return "I couldn't confirm \(gate.displayName) on this Mac." }
            return "I need \(gate.displayName) for this. You can turn it on in System Settings."
        }
        return nil
    }

    @concurrent public static func cardReadings(
        _ ids: [String], mode: InlineInteraction.AccessMode?, throughFirstDenial: Bool = false
    ) async -> [(id: String, reading: SystemPermissionSnapshot)] {
        var cached: Set<SystemPermissionCapability>??
        var readings: [(id: String, reading: SystemPermissionSnapshot)] = []
        for id in ids {
            guard let gate = cardSettingsCapability(id) else { continue }
            let reading = await cardReading(id, gate: gate, mode: mode, cached: &cached)
            readings.append((id, reading))
            if throughFirstDenial, reading.status != .granted { break }
        }
        return readings
    }

    private static func cardReading(
        _ id: String, gate: SystemPermissionCapability, mode: InlineInteraction.AccessMode?,
        cached: inout Set<SystemPermissionCapability>??
    ) async -> SystemPermissionSnapshot {
        if let bundleID = AppleScriptExecution.automationTarget(id) {
            let permission = await AppleScriptExecution.automationPermission(bundleID: bundleID)
            let status: SystemPermissionStatus = switch permission.objectValue?["state"] {
            case .string("allowed"): .granted
            case .string("denied"): .denied
            case .string("needs_consent"): .notDetermined
            default: .unknown
            }
            return .init(capability: gate, status: status, detail: (try? permission.serialize(pretty: false)) ?? "Automation consent unavailable.",
                         appClosed: permission.objectValue?["code"] == .int(-600))
        }
        switch gate {
        case .notifications: return .init(capability: gate, status: await notificationStatus())
        case .fullDiskAccess: return fullDiskAccessSnapshot()
        case .photos: return photosAuthorization()
        case .contacts:
            let contacts = contactsAuthorization()
            return .init(capability: gate, status: contacts.grant, limit: contacts.limited ? "Selected contacts only" : nil)
        case .calendars:
            let access = EKEventStore.authorizationStatus(for: .event)
            guard access == .writeOnly else { return .init(capability: gate, status: mapEKStatus(access)) }
            return .init(capability: gate, status: mode == .write ? .granted : .denied, limit: "Adding events only")
        default: return .init(capability: gate, status: await statusAsync(gate, cached: &cached))
        }
    }

    public static func frictionOrder(_ ids: [String]) -> [String] {
        func rank(_ id: String) -> Int {
            switch cardSettingsCapability(id) {
            case .accessibility: return 1
            case .screenRecording, .inputMonitoring: return 2
            case .fullDiskAccess: return 3
            default: return 0
            }
        }
        var seen = Set<String>()
        let unique = ids.filter { seen.insert(grantTarget($0) ?? $0).inserted }
        return unique.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    @concurrent public static func waitingOn(
        _ ids: [String], mode: InlineInteraction.AccessMode?, passed: Set<String> = []
    ) async -> InlineInteraction.WaitingOn? {
        waitingOn(await cardReadings(frictionOrder(ids), mode: mode), passed: passed)
    }

    public static func waitingOn(_ readings: [(id: String, reading: SystemPermissionSnapshot)], passed: Set<String>) -> InlineInteraction.WaitingOn? {
        var restart = false
        var left: String?
        for (id, reading) in readings {
            if reading.status == .granted {
                if reading.needsRestart { restart = true }
                continue
            }
            if !passed.contains(id) { return .target(id) }
            if left == nil { left = id }
        }
        if restart { return .restart }
        return left.map { .target($0) }
    }

    @concurrent public static func reachNow() async -> (text: String, detail: JSONValue) {
        var cached: Set<SystemPermissionCapability>??
        var granted: [String] = [], off: [String] = [], restart: [String] = [], unknown: [String] = []
        var fields: [String: JSONValue] = [:]
        var automation: [String] = []
        for sense in await SystemPermissionSense.onThisMac() {
            let gate = sense.capability, key = gate == .automation ? "automation." + sense.name.lowercased() : gate.rawValue
            let reading = await cardReading(sense.id, gate: gate, mode: nil, cached: &cached)
            if gate == .automation {
                let words = switch reading.status {
                case .granted: "granted"
                case .denied, .restricted: "denied"
                case .notDetermined: "not asked yet"
                case .unknown: reading.appClosed ? "unread while \(sense.name) is not running" : "unknown (" + reading.detail + ")"
                }
                automation.append(sense.name + " " + words)
                fields[key] = .string(reading.appClosed ? "app_not_running" : reading.status == .notDetermined ? "not_determined" : reading.status.rawValue)
                continue
            }
            switch reading.status {
            case .unknown:
                let cause = reading.detail.isEmpty ? "macOS gave no reading" : reading.detail
                unknown.append(gate.displayName + " (" + cause + ")")
                fields[key] = .object(["status": .string("unknown"), "cause": .string(cause)])
            case .granted where reading.needsRestart:
                restart.append(gate.displayName)
                fields[key] = .string("granted_after_restart")
            case .granted:
                granted.append(gate.displayName)
                fields[key] = .string("granted")
            case .denied, .notDetermined, .restricted:
                off.append(gate.displayName)
                fields[key] = .string(reading.status.rawValue)
            }
        }
        func list(_ names: [String]) -> String { names.isEmpty ? "none" : names.joined(separator: ", ") }
        var text = "macOS grants now, read by the app itself: granted: \(list(granted)); not granted: \(list(off))"
        if !restart.isEmpty { text += "; granted, takes effect after one restart: \(list(restart))" }
        if !unknown.isEmpty { text += "; unknown: \(list(unknown))" }
        text += "; Automation: \(list(automation))."
        return (text, .object(fields))
    }

    static func notificationStatus() async -> SystemPermissionStatus {
        let completion = ContinuationOnce<SystemPermissionStatus>()
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional: completion.resume(.granted)
            case .notDetermined: completion.resume(.notDetermined)
            case .denied: completion.resume(.denied)
            default: completion.resume(.unknown)
            }
        }
        return await completion.wait(budget: OperationWaitBudget().capped(seconds: 3), cancellingWith: .unknown)
    }

    public static func settingsPath(_ capability: SystemPermissionCapability) -> String {
        capability == .notifications ? "System Settings → Notifications → NativeAgent"
            : "System Settings → Privacy & Security → \(capability.displayName)"
    }

    private static func photosAuthorization() -> SystemPermissionSnapshot {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: .init(capability: .photos, status: .granted)
        case .limited: .init(capability: .photos, status: .granted, limit: "Selected photos only")
        case .denied: .init(capability: .photos, status: .denied)
        case .restricted: .init(capability: .photos, status: .restricted)
        case .notDetermined: .init(capability: .photos, status: .notDetermined)
        @unknown default: .init(capability: .photos, status: .unknown)
        }
    }
}
