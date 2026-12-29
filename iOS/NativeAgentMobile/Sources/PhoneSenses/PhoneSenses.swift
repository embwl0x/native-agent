import Observation
import CoreLocation
import CoreMotion
import Foundation
import Intents
import NativeAgentShared
import SwiftUI
import UIKit

// Blueprint: | `PhoneSenses.swift` | Opt-in senses as a state: the newest reading of each, its setup and the day's beginnings of movement, kept for one pairing and written into this phone's own record once a wake's readings are in |
@MainActor
@Observable
final class PhoneSenses: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = PhoneSenses()
    private struct State: Codable, Sendable {
        var enabled: Set<PhoneSenseEvent.Source> = []
        var pairing: String?
        var latest: [String: PhoneSenseEvent] = [:]
        var moved: [PhoneSenseEvent]?
    }
    private(set) var enabled: Set<PhoneSenseEvent.Source> = [] {
        didSet { SharedChatInbox.sharesPicturePlace = enabled.contains(.location) }
    }
    var errorMessage: String?
    private(set) var setups: [PhoneSenseEvent.Source: PhoneSenseEvent.Setup] = [:]
    @ObservationIgnored private var state = State()
    @ObservationIgnored private var underway = 0
    @ObservationIgnored var told: [PhoneSenseEvent]?
    private var available = false
    @ObservationIgnored private var work: Task<Void, Never>?
    private let storage = MobileLocalStorage()
    private let file = URL.applicationSupportDirectory.appendingPathComponent("phone-senses.json")
    private let motion = CMMotionActivityManager()
    private let location = CLLocationManager()
    @ObservationIgnored private var motionQuery: UUID?
    @ObservationIgnored private var setupReadAt: Date?
    @ObservationIgnored private var focusAuthorization: Task<Void, Never>?
    @ObservationIgnored private lazy var bodyReadings = PhoneBodyReadings(owner: self)
    @ObservationIgnored private var restoring: Task<Void, Never>?

    private override init() {
        super.init()
        location.delegate = self
    }

    var restorationTask: Task<Void, Never>? {
        guard !available else { return nil }
        if let restoring { return restoring }
        let file = file
        let task = Task {
            defer { restoring = nil }
            do {
                state = try await Task.detached(priority: .utility) {
                    let data: Data
                    do { data = try Data(contentsOf: file) }
                    catch CocoaError.fileReadNoSuchFile { return State() }
                    return try JSONDecoder().decode(State.self, from: data)
                }.value
                enabled = state.enabled
                available = true
                errorMessage = nil
                if underway == 0 { wake() }
            } catch {
                errorMessage = "I couldn’t read your phone senses. Unlock this \(PhoneDevice.name) and try again."
            }
        }
        restoring = task
        return task
    }

    private func enqueue(_ body: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        let restoration = restorationTask
        let previous = work
        underway += 1
        let next = Task {
            await previous?.value
            await restoration?.value
            if available {
                do { try await body() }
                catch { errorMessage = "Phone senses are waiting: \(error.localizedDescription)" }
            }
            underway -= 1
            if underway == 0, available { await tell() }
        }
        work = next
        return next
    }

    private func save(_ change: (inout State) throws -> Void) async throws {
        var next = state
        try change(&next)
        try await storage.checkpoint(next, to: file)
        state = next
        if enabled != next.enabled { enabled = next.enabled }
    }

    private var pairing: String? { AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests) }

    @discardableResult
    func set(_ source: PhoneSenseEvent.Source, enabled value: Bool, authority: PhoneSettingWrite) -> Task<Void, Never> {
        return enqueue {
            guard source != .places else { throw PhoneLocalSetting.failure("Use the saved place's switch.") }
            try authority.check(raising: value && !self.state.enabled.contains(source))
            if value {
                guard self.pairing != nil && iCloudBridge.shared.usesCloudKitDeviceTransport else {
                    self.errorMessage = "Pair this \(PhoneDevice.name) with the Mac over CloudKit before sharing a phone sense."; return
                }
                try await self.reconcilePairing()
            }
            try await self.save { state in
                try authority.checkMutation(String(state.enabled.contains(source)), raising: value && !state.enabled.contains(source))
                if value { state.enabled.insert(source) } else { state.enabled.remove(source) }
                if source == .motion, !value { state.moved = nil }
            }
            try authority.check(raising: value)
            if source == .focus, value {
                self.requestFocusAuthorization(authority: authority)
            }
            if source == .motion {
                self.motionQuery = nil
            }
            if source == .motion, value { self.queryMotion(allowPrompt: true) }
            if source == .location, value, self.location.authorizationStatus != .authorizedAlways {
                self.location.requestAlwaysAuthorization()
            }
            if value { self.bodyReadings.requestPermission(for: source) }
            if !value { try await self.record(source, value: "disabled") }
            try await self.sample()
        }
    }

    private func requestFocusAuthorization(authority: PhoneSettingWrite) {
        guard focusAuthorization == nil else { return }
        focusAuthorization = Task {
            defer { focusAuthorization = nil }
            guard enabled.contains(.focus) else { return }
            do { try authority.check(raising: true) }
            catch { errorMessage = error.localizedDescription; return }
            let status = await INFocusStatusCenter.default.requestAuthorization()
            if enabled.contains(.focus), status != .authorized {
                errorMessage = "Focus is unknown. Allow Focus Status in \(PhoneDevice.name) Settings to share it."
            }
            wake()
        }
    }

    var settingControls: [PhoneLocalSetting] {
        PhoneSenseEvent.Source.allCases.filter { $0 != .places }.map { source in
            PhoneLocalSetting(id: "phone.senses.\(source.rawValue)", label: "\(PhoneDevice.name) \(source.title)", type: "boolean",
                read: { try self.settingEnabled(source) ? "true" : "false" }, write: { value, authority in
                    let wanted = try PhoneLocalSetting.boolean(value)
                    if try self.settingEnabled(source) == wanted { return }
                    await self.set(source, enabled: wanted, authority: authority).value
                    guard try self.settingEnabled(source) == wanted else {
                        throw PhoneLocalSetting.failure(self.errorMessage ?? "The phone sense switch did not change.")
                    }
                }, approval: { try PhoneLocalSetting.boolean($0) && !self.settingEnabled(source) })
        }
    }
    private func settingEnabled(_ source: PhoneSenseEvent.Source) throws -> Bool {
        guard available else {
            throw PhoneLocalSetting.failure(errorMessage ?? "I can’t read your phone senses yet. Unlock this \(PhoneDevice.name) and try again.")
        }
        return enabled.contains(source)
    }

    func wake() { _ = enqueue { try await self.sample() } }

    private func reconcilePairing() async throws {
        guard let store = iCloudBridge.shared.pairingStore else {
            throw DeviceSyncError.notConfigured
        }
        let identity = try store.sensePairingIdentity()
        guard state.pairing != identity else { return }
        try await save { state in
            state.enabled = []; state.moved = nil; state.latest = [:]; state.pairing = identity
        }
        UIDevice.current.isBatteryMonitoringEnabled = false
        location.stopMonitoringSignificantLocationChanges()
        motionQuery = nil
        bodyReadings.stop()
    }

    private func sample() async throws {
        try await reconcilePairing()
        UIDevice.current.isBatteryMonitoringEnabled = state.enabled.contains(.charging) || state.enabled.contains(.battery)
        if !state.enabled.isEmpty, location.authorizationStatus == .authorizedAlways,
           CLLocationManager.significantLocationChangeMonitoringAvailable() {
            location.startMonitoringSignificantLocationChanges()
        } else { location.stopMonitoringSignificantLocationChanges() }
        let sampled = PhoneSenseEvent.Source.allCases.map { source in
            (source, source == .places ? PhonePlaces.shared.senseSetup : setup(for: source))
        }
        let current = Dictionary(uniqueKeysWithValues: sampled)
        if current != setups { setups = current }
        for (source, setup) in sampled { try await record(source, value: "setup", setup: setup) }
        setupReadAt = Date()
        if state.enabled.contains(.focus) {
            let center = INFocusStatusCenter.default
            let focused = center.authorizationStatus == .authorized ? center.focusStatus.isFocused : nil
            try await record(.focus, value: focused.map { $0 ? "on" : "off" } ?? "unknown")
        }
        if state.enabled.contains(.charging) {
            let battery = UIDevice.current.batteryState
            let value = battery == .charging || battery == .full ? "charging" : battery == .unplugged ? "unplugged" : "unknown"
            let hour = Calendar.current.component(.hour, from: Date())
            try await record(.charging, value: value, night: hour >= 22 || hour < 7)
        }
        if state.enabled.contains(.motion) { queryMotion(allowPrompt: false) }
        if state.enabled.contains(.location) {
            if locationAuthorization.permitsFix, let fix = location.location, fix.horizontalAccuracy >= 0,
               fix.timestamp.timeIntervalSinceNow <= 0 {
                try await record(.location, value: "known", at: fix.timestamp, locationFix: .init(latitude: fix.coordinate.latitude,
                    longitude: fix.coordinate.longitude, accuracy: fix.horizontalAccuracy))
            } else { try await record(.location, value: "unknown") }
        }
        bodyReadings.sample(enabled: state.enabled, pairing: pairing)
    }

    private func setup(for source: PhoneSenseEvent.Source) -> PhoneSenseEvent.Setup {
        let on = state.enabled.contains(source)
        if source == .motion {
            let status = CMMotionActivityManager.authorizationStatus()
            let permission = Self.motionPermission(status)
            return .init(enabled: on, required: "Motion & Fitness", permission: permission,
                missing: (on ? [] : ["turn on Motion in NativeAgent Settings → Phone senses"])
                    + (status == .authorized ? [] : ["allow Motion & Fitness in \(PhoneDevice.name) Settings"])
                    + (CMMotionActivityManager.isActivityAvailable() ? [] : ["motion activity unavailable on this device"]))
        }
        if source == .focus {
            let status = INFocusStatusCenter.default.authorizationStatus
            let permission: String = switch status {
            case .authorized: "authorized"
            case .denied: "denied"
            case .restricted: "restricted"
            case .notDetermined: "not determined"
            @unknown default: "unrecognized iOS status"
            }
            return .init(enabled: on, required: "Focus Status", permission: permission,
                missing: (on ? [] : ["turn on Focus in NativeAgent Settings → Phone senses"])
                    + (status == .authorized ? [] : ["allow Focus Status in \(PhoneDevice.name) Settings"]))
        }
        if source == .location {
            let authorization = locationAuthorization
            return .init(enabled: on, locationAuthorization: authorization,
                missing: (on ? [] : ["turn on Location in NativeAgent Settings → Phone senses"])
                    + (authorization == .always ? [] : ["allow Location Always in \(PhoneDevice.name) Settings → Apps → NativeAgent"]),
                detail: "Last known position when iOS wakes the app or the \(PhoneDevice.name) moves about 500 m, and where a photo the user chooses to send was taken; no live tracking.")
        }
        return bodyReadings.setup(for: source, enabled: on)
    }

    var setupCheck: PhoneSenseSetupCheck? {
        guard let setupReadAt, let pairing, state.pairing == pairing else { return nil }
        let told = PhoneSenseEvent.Source.allCases.compactMap { state.latest[Self.slot($0, value: "setup")] }
        guard told.count == PhoneSenseEvent.Source.allCases.count else { return nil }
        return PhoneSenseSetupCheck(revision: PhoneSenseSetupCheck.revision(of: told), at: setupReadAt)
    }

    private var locationAuthorization: PhoneSenseEvent.LocationAuthorization {
        switch location.authorizationStatus {
        case .authorizedAlways: .always
        case .authorizedWhenInUse: .whileInUse
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .unrecognized
        }
    }

    static func motionPermission(_ status: CMAuthorizationStatus) -> String {
        switch status {
        case .authorized: "authorized"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "not determined"
        @unknown default: "unrecognized iOS status"
        }
    }

    func observed(_ source: PhoneSenseEvent.Source, value: String, summary: String? = nil, pairing key: String?, at: Date) {
        _ = enqueue {
            guard key == self.pairing, self.state.enabled.contains(source) else { return }
            try await self.record(source, value: value, at: at, summary: summary)
        }
    }

    private func queryMotion(allowPrompt: Bool) {
        guard motionQuery == nil else { return }
        guard CMMotionActivityManager.isActivityAvailable(),
              CMMotionActivityManager.authorizationStatus() == .authorized
                || (allowPrompt && CMMotionActivityManager.authorizationStatus() == .notDetermined) else {
            _ = enqueue {
                guard self.state.enabled.contains(.motion) else { return }
                try await self.record(.motion, value: "unknown")
            }
            return
        }
        let query = UUID(), key = pairing
        motionQuery = query
        let end = Date()
        let opened = end.addingTimeInterval(-PhoneSenseEvent.motionWindow)
        motion.queryActivityStarting(from: opened, to: end, to: .main) { activities, error in
            let last = activities?.max { $0.startDate < $1.startDate }
            var flags: [String] = []
            var confidence: String?
            var began: Date?
            if error == nil, let last {
                if last.stationary { flags.append("stationary") }
                if last.walking { flags.append("walking") }
                if last.running { flags.append("running") }
                if last.cycling { flags.append("cycling") }
                if last.automotive { flags.append("driving") }
                if last.unknown { flags.append("unknown") }
                confidence = switch last.confidence {
                case .low: "low"
                case .medium: "medium"
                case .high: "high"
                @unknown default: nil
                }
                began = last.startDate
            }
            let value = flags.isEmpty ? "unknown" : flags.joined(separator: "+")
            let isUnderway = began.map { $0 <= opened.addingTimeInterval(1) } ?? false
            let startedAt = isUnderway ? nil : began, underwayAt = isUnderway ? opened : nil
            let reportedConfidence = confidence, failure = error?.localizedDescription
            Task { @MainActor in
                guard self.motionQuery == query else { return }
                self.motionQuery = nil
                _ = self.enqueue {
                    guard self.state.enabled.contains(.motion), self.pairing == key else { return }
                    if let failure { self.errorMessage = "Phone motion unavailable: \(failure)" }
                    try await self.record(.motion, value: value, at: end, confidence: reportedConfidence,
                                          activityStartedAt: startedAt, activityUnderwayAt: underwayAt)
                    let setup = self.setup(for: .motion)
                    if self.setups[.motion] != setup { self.setups[.motion] = setup }
                    try await self.record(.motion, value: "setup", setup: setup)
                }
            }
        }
    }

    private func record(_ source: PhoneSenseEvent.Source, value: String, night: Bool? = nil, at: Date = Date(),
                        setup: PhoneSenseEvent.Setup? = nil, confidence: String? = nil, activityStartedAt: Date? = nil,
                        activityUnderwayAt: Date? = nil, summary: String? = nil, locationFix: PhoneSenseEvent.LocationFix? = nil) async throws {
        guard let pairing, state.pairing == pairing else { return }
        let slot = Self.slot(source, value: value)
        let previous = state.latest[slot]
        guard previous.map({ $0.timestamp <= at }) ?? true else { return }
        let held = value != "setup" && previous.map { at.timeIntervalSince($0.timestamp) > 10 * 60 } == true
        guard held || previous?.value != value || previous?.localNight != night || previous?.setup != setup
            || previous?.confidence != confidence || (activityUnderwayAt == nil && previous?.activityStartedAt != activityStartedAt)
            || previous?.locationFix != locationFix || (locationFix == nil && previous?.summary != summary) else { return }
        let event = PhoneSenseEvent(source: source, value: value, timestamp: at, localNight: night,
            setup: setup, confidence: confidence, activityStartedAt: activityStartedAt,
            activityUnderwayAt: activityUnderwayAt, summary: summary, locationFix: locationFix)
        guard event.isValid else { throw DeviceSyncError.underlying(message: "Invalid \(source.title) evidence was not kept.") }
        try await save { state in
            if let began = event.movementBeganAt, previous?.movementBeganAt != began {
                state.moved = Self.beginnings(state.moved ?? [], then: event)
            }
            state.latest[slot] = event
        }
    }

    private static func slot(_ source: PhoneSenseEvent.Source, value: String) -> String {
        source.rawValue + (value == "setup" ? "/setup" : "")
    }

    private static func beginnings(_ moved: [PhoneSenseEvent], then event: PhoneSenseEvent) -> [PhoneSenseEvent] {
        guard let began = event.movementBeganAt else { return moved }
        let today = moved.filter { item in
            item.movementBeganAt.map { Calendar.current.isDate($0, inSameDayAs: began) } == true
        } + [event]
        return today.count > 16 ? [today[0]] + today.suffix(15) : today
    }

    var standing: [PhoneSenseEvent] {
        guard let pairing, state.pairing == pairing else { return [] }
        let latest = Array(state.latest.values), known = Set(latest.map(\.id))
        return (latest + (state.moved ?? []).filter { !known.contains($0.id) }).sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
    }

    private func tell() async {
        guard pairing != nil, motionQuery == nil, !bodyReadings.isAsking, standing != told else { return }
        do {
            try await BackgroundTime.hold("NativeAgent senses") { try await PhoneHand.shared.show(isLooking: PhoneHand.isInFront) }
        } catch { errorMessage = "Phone sense readings are waiting to sync: \(error.localizedDescription)" }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { wake() }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { wake() }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        errorMessage = "Phone wake location unavailable: \(error.localizedDescription)"
    }
}

struct PhoneSensesSettings: View {
    private let senses = PhoneSenses.shared
    private var session: FacePageSession { iCloudSyncEngine.shared.pageSessions.page("phone-senses") }
    var body: some View {
        FaceView(face: face, door: door, session: session).task { senses.wake() }
    }
    private var face: PartFace {
        var needsAccess = false
        var rows = senses.settingControls.map { control -> PartFace.Row in
            let row = control.row()
            var detail = row.unavailableReason ?? description(control.id)
            if let source = PhoneSenseEvent.Source(rawValue: String(control.id.dropFirst("phone.senses.".count))),
               [PhoneSenseEvent.Source.motion, .focus, .location, .music, .photos].contains(source), let setup = senses.setups[source] {
                detail += "\n\(setup.required) — \(setup.permission)."
                if setup.enabled == true, !setup.missing.isEmpty {
                    detail += " " + setup.missing.joined(separator: ", ") + "."
                    needsAccess = true
                }
            }
            return .init(id: control.id, title: control.label, detail: detail,
                control: row.value.map { .init(on: $0 == "true", call: .init("phone.sense.set", ["id": .string(control.id)])) })
        }
        if needsAccess {
            rows.append(.init(id: "access", title: "Check access for enabled senses.",
                actions: [.init(id: "open", label: "Open \(PhoneDevice.name) Settings", call: .init("phone.settings.open"))]))
        }
        if let error = senses.errorMessage { rows.append(.init(id: "error", title: error, tone: .failed)) }
        return .init(sections: [.init(id: "senses", title: "Phone senses", footer: """
            All start off. A switch sends that sense's readings to your Mac through your iCloud. Your Mac keeps the latest of each and some earlier \
            ones, 64 in all. Recent readings and changes can reach the AI provider you chose, with a message or while your agent works by itself, and \
            your agent can look up the kept ones. Turning a switch off stops new readings; kept ones stay until others replace them. What is on, off or not allowed is always shared, so \
            your agent can help. Only Location shares coordinates. Always location, if allowed, can wake a reading. iOS may delay readings; silence \
            means unknown.
            """, rows: rows)])
    }
    private var door: ClosureFaceDoor {
        ClosureFaceDoor(open: { _ in }, waitingOn: "this \(PhoneDevice.name)'s sense preferences") { submission in
            do {
                if submission.expectedCall.action == "phone.settings.open" {
                    if !submission.checking { try await PhoneLocalSetting.openSettings() }
                    return .init(effects: .none, accepted: true)
                }
                guard let id = submission.expectedCall.args["id"]?.stringValue,
                      let control = senses.settingControls.first(where: { $0.id == id }), let write = control.write else {
                    throw PhoneLocalSetting.refusal("Read the phone sense before changing it.")
                }
                if !submission.checking {
                    guard let value = submission.value, ["on", "off"].contains(value) else {
                        throw PhoneLocalSetting.refusal("This phone sense switch takes on or off.")
                    }
                    try await write(value == "on" ? "true" : "false", .person)
                }
                let value = try control.read()
                return .init(effects: .known, accepted: true,
                    committed: [.init(id: "value", value: .string(value == "true" ? "on" : "off"))])
            } catch { return .interrupted(error) }
        }
    }
    private func description(_ id: String) -> String {
        switch id {
        case "phone.senses.motion": "Reads whether you're still, walking, running, cycling or in a vehicle, and how sure it is. Requires Motion & Fitness access."
        case "phone.senses.focus": "Reads Focus on, off or unknown, without its name. Requires Focus Status access."
        case "phone.senses.charging": "Reads charging and whether it is night. Sleep is only an inference, never a fact."
        case "phone.senses.battery": "Reads the battery percentage. Earlier percentages can stay on your Mac."
        case "phone.senses.headphones": "Reads this app's audio route, without device names. Bluetooth does not prove headphones."
        case "phone.senses.network": "Reads network kind or unavailability, without names or addresses."
        case "phone.senses.music":
            "Reads whether Music is playing, with song title and artist, never audio. Earlier songs can stay on your Mac. Requires Media & Apple Music access."
        case "phone.senses.location":
            """
            Reads where this \(PhoneDevice.name) last was, coordinates included. That reaches the AI provider only when your agent looks it up. While this is on, \
            a photo you choose also says where it was taken, and that goes to the AI provider with the photo. No live tracking.
            """
        case "phone.senses.photos": "Reads only today's visible photo count; Limited Access counts your selection, never images."
        default: "Read this phone sense's setup before enabling it."
        }
    }
}
