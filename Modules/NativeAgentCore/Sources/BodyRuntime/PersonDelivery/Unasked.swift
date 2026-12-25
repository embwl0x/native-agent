import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `Unasked.swift` | The saved reach for unrequested news, applied once at filing and checked against the same choice before dispatch |

enum Unasked: String, CaseIterable, Sendable {
    case off, later, now

    struct Changed: BodySignal {}

    struct Scheduled: TurnPart, Sendable {
        static let unset: Self? = nil
        static let evidence = "scheduled_action"
        let action: String
        let requested: Bool
    }

    static func requested(_ action: String, in turn: Turn?) -> Bool {
        if let scheduled = turn?[Scheduled.self] { return scheduled.requested && scheduled.action == action }
        return QuietSetting.userOpened(turn)
    }

    static let id = "notifications.raise_unasked"
    var title: String {
        switch self {
        case .off: "Off"
        case .later: "When I'm back"
        case .now: "As it happens"
        }
    }

    static func level(_ policy: [String: JSONValue]) throws -> Self {
        guard try TrustCenter.policyFlag(policy, block: "inboxPolicy", key: "enabled", default: true) else { return .off }
        return try TrustCenter.policyFlag(policy, block: "inboxPolicy", key: "onReturn", default: false) ? .later : .now
    }

    static var setting: QuietSetting {
        QuietSetting(id: id, page: "notifications", label: "Raise things unasked", kind: .choice,
            choices: allCases.map(\.rawValue),
            note: "Off keeps news in Inbox. When I'm back groups it on return. I still send answers, reminders and decisions.",
            read: { host in
                let root = host.dataRootOverride ?? PersistenceCore.defaultDataRoot()
                return .string(try level(TrustCenter(dataRoot: root).loadSavedPolicyChecked()).rawValue)
            },
            write: { host, value, context in
                guard let raw = value.stringValue, let next = Self(rawValue: raw) else {
                    throw QuietSettingError.badValue("Choose when I raise things unasked.")
                }
                let root = host.dataRootOverride ?? PersistenceCore.defaultDataRoot()
                guard try level(TrustCenter(dataRoot: root).loadSavedPolicyChecked()) != next else { return }
                let allowed = QuietSetting.mayRaise(id, value, context.turn)
                let fields: [String: Any] = ["enabled": next != .off, "onReturn": next == .later, "revision": UUID().uuidString]
                let saved = try await TrustPolicyToolWriter.applyTrustPolicyPatch(
                    body: ["inboxPolicy": fields],
                    dataRoot: root, guardedByLockedPolicy: { policy in
                        let current = try level(policy)
                        if !allowed, next != .off, current == .off || next == .now && current != .now {
                            throw QuietSetting.refusal("Raise things unasked")
                        }
                    })
                host.applySavedTrustPolicy(saved, status: "Notification policy saved")
                NotificationCenter.default.post(Changed())
                try await retire(at: root)
            }
        ).shown(on: "settings").userRaises()
    }

    static func notice(at root: URL, requested: Bool) throws -> Experience.Notice {
        if requested { return .requested }
        let policy = try TrustCenter(dataRoot: root).loadSavedPolicyChecked()
        let revision: String
        if let saved = policy["inboxPolicy"]?.objectValue?["revision"] {
            guard case .string(let raw) = saved else { throw TrustCenter.policyUnavailable("Unreadable notification revision.") }
            revision = raw
        } else { revision = "" }
        switch try level(policy) {
        case .off: return .inbox
        case .later: return .onReturn(revision)
        case .now: return .immediate(revision)
        }
    }

    static func current(_ matter: Experience, at root: URL, choice: Experience.Notice? = nil) throws -> Bool {
        if matter.owes["decide"] != nil || matter.notice == .requested { return true }
        if matter.notice == nil {
            if matter.id.hasPrefix("requested-result:") || matter.id.hasPrefix("bot_condition:") || (matter.id.hasPrefix("desk_notify:") && matter.id.hasSuffix(":explicit")) { return true }
            if matter.id.hasPrefix("intention.say:"), matter.face?.subtitle?.hasPrefix("Your reminder, ") == true { return true }
        }
        let live = try choice ?? notice(at: root, requested: false)
        return live != .inbox && live == (matter.notice ?? .immediate(""))
    }

    static func retire(at root: URL) async throws {
        let owner = ForPerson.at(root)
        let matters = try await owner.matters()
        let choice = try notice(at: root, requested: false)
        for matter in matters where matter.isOpen {
            if try !current(matter, at: root, choice: choice) { try await owner.retireNotice(matter) }
        }
    }
}

extension ForPerson {
    @discardableResult
    func tell(_ matter: Matter, doors: [Door], steeredBy: [String] = ["unrecorded"], decided: Experience.Notice? = nil) async throws -> Filed {
        let notice: Experience.Notice = try doors.isEmpty ? .inbox : (decided ?? Unasked.notice(at: root, requested: matter.requested))
        let destinations: [Door]
        switch notice {
        case .requested, .immediate: destinations = doors
        case .inbox: destinations = []
        case .onReturn: destinations = Door.person(thread: nil)
        }
        return try await file(matter, doors: destinations, notice: notice, steeredBy: steeredBy)
    }
}
