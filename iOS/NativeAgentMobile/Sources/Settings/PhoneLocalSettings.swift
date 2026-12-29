import Foundation
import UIKit
import NativeAgentShared

// Blueprint: | `PhoneLocalSettings.swift` | Owner-declared local controls; signed requests read current owners and use consent sheets for raises |

@MainActor
enum PhoneSettingWrite: Sendable {
    case person
    case request(Admission)

    @MainActor
    final class Admission {
        let request: PhoneRequest
        var refusal: Error?
        init(_ request: PhoneRequest, pairing: String, approved: Bool, stillAuthorized: @escaping @MainActor @Sendable () -> Bool) {
            self.request = request
            self.pairing = pairing
            self.approved = approved
            self.stillAuthorized = stillAuthorized
        }
        let pairing: String
        let approved: Bool
        let stillAuthorized: @MainActor @Sendable () -> Bool
    }
    func checkMutation(_ current: String, raising: Bool = false) throws {
        guard case .request(let admission) = self else { return }
        do {
            try check(raising: raising)
            guard current == admission.request.expected else {
                throw PhoneLocalSetting.failure("The setting changed since I read it. I left it alone.")
            }
        } catch {
            admission.refusal = error
            throw error
        }
    }

    func check(raising: Bool = false) throws {
        guard case .request(let admission) = self else { return }
        if let session = admission.request.session, session != PhoneRequests.shared.openSession {
            throw PhoneLocalSetting.failure("That session ended. Read the setting again.")
        }
        guard admission.stillAuthorized(),
              admission.pairing == AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests) else {
            throw PhoneLocalSetting.failure(
                "The phone request ended or pairing changed before this effect. Read the current setting before another change.")
        }
        guard !raising || admission.approved else {
            throw PhoneLocalSetting.failure("This now raises phone sharing authority. Ask again so the \(PhoneDevice.name) can show its approval sheet.")
        }
    }
}

@MainActor
struct PhoneLocalSetting {
    let id: String
    let label: String
    let type: String
    var choices: [String] = []
    let read: () throws -> String
    var ownsChildSettings = false
    var write: ((String, PhoneSettingWrite) async throws -> Void)?
    var approval: (String) throws -> Bool = { _ in false }

    func row() -> MobileAppSetting {
        do {
            return MobileAppSetting(id: id, page: "pairing", label: label, type: type,
                choices: choices, writable: write != nil, value: try read())
        } catch {
            return MobileAppSetting(id: id, page: "pairing", label: label, type: type,
                choices: choices, writable: false, value: nil, unavailableReason: error.localizedDescription)
        }
    }

    static func openSettings() async throws {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { throw refusal("\(PhoneDevice.name) Settings has no URL.") }
        guard await UIApplication.shared.open(url) else { throw failure("\(PhoneDevice.name) Settings could not be opened.") }
    }

    static func boolean(_ value: String) throws -> Bool {
        guard value == "true" || value == "false" else { throw failure("This switch takes true or false.") }
        return value == "true"
    }

    static func failure(_ message: String) -> DeviceSyncError { .underlying(message: message) }
    static func refusal(_ message: String) -> WireFailure {
        WireFailure(code: "phone_setting_refused", message: message, cause: nil, effects: .none)
    }
}

@MainActor
enum PhoneLocalSettings {
    static func controls() async -> [PhoneLocalSetting] {
        await PhoneSenses.shared.restorationTask?.value
        await PhonePlaces.shared.restorationTask?.value
        return [NativeAgentAppearance.settingControl, HazeColor.settingControl]
            + PhoneSenses.shared.settingControls + PhonePlaces.shared.settingControls
    }

    static func validate(_ request: PhoneRequest) -> Bool {
        if request.kind == .settingsRead { return request.params.isEmpty || Set(request.params.keys) == ["id"] }
        if request.kind == .settingsWrite { return Set(request.params.keys) == ["id", "value"] }
        if request.kind == .withdraw { return Set(request.params.keys) == ["request"] }
        return request.params.isEmpty
    }

    static func needsApproval(_ request: PhoneRequest) async throws -> Bool {
        guard request.kind == .settingsWrite, let id = request.params["id"], let value = request.params["value"] else { return false }
        let control = try Self.control(id: id, among: await controls())
        guard request.session != nil, request.session == PhoneRequests.shared.openSession else {
            throw PhoneLocalSetting.failure("That session ended. Read the setting again.")
        }
        guard try control.read() == request.expected else {
            throw PhoneLocalSetting.failure("The setting changed since I read it. I left it alone.")
        }
        return try control.approval(value)
    }

    private static func control(id: String, among controls: [PhoneLocalSetting]) throws -> PhoneLocalSetting {
        if let control = controls.first(where: { $0.id == id }) { return control }
        for owner in controls where owner.ownsChildSettings && id.hasPrefix(owner.id + ".") {
            _ = try owner.read()
        }
        throw PhoneLocalSetting.failure("This \(PhoneDevice.name) supplied no control for this id. Read phone.settings for current ids and any owner-read errors.")
    }

    static func perform(_ request: PhoneRequest, approved: Bool, pairing: String,
                        stillAuthorized: @escaping @MainActor @Sendable () -> Bool) async throws
        -> (values: [String: String], previous: MobileAppSetting?) {
        let admission = PhoneSettingWrite.Admission(request, pairing: pairing, approved: approved, stillAuthorized: stillAuthorized)
        let authority = PhoneSettingWrite.request(admission)
        let controls = await controls()
        try authority.check()
        guard let id = request.params["id"] else {
            guard request.kind == .settingsRead else { throw PhoneLocalSetting.failure("Name the \(PhoneDevice.name) setting.") }
            return (["settings": String(decoding: try JSONEncoder().encode(controls.map { $0.row() }), as: UTF8.self)], nil)
        }
        let control = try Self.control(id: id, among: controls)
        var previous: MobileAppSetting?
        if request.kind == .settingsWrite {
            guard let value = request.params["value"], let write = control.write else {
                throw PhoneLocalSetting.failure("This control is read only. Use its named Settings page.")
            }
            let before = control.row()
            guard request.session != nil, let current = before.value else {
                throw PhoneLocalSetting.failure(before.unavailableReason ?? "That session ended. Read the setting again.")
            }
            try authority.checkMutation(current, raising: control.approval(value))
            previous = before
            do { try await write(value, authority) }
            catch { throw admission.refusal ?? error }
            if let failure = admission.refusal { throw failure }
        }
        return (["setting": String(decoding: try JSONEncoder().encode(control.row()), as: UTF8.self)], previous)
    }
}
