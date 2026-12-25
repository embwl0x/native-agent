import Foundation
import SenseCore
import Synchronization
import UserNotifications
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `NativeAgentNotifications.swift` | Post Mac notifications, each carrying the page, card or very message it announces, take back what the user knows, and settle callbacks, authorization and shutdown |

extension NativeAgentNotifications {
    private static func postAccepted(
        title: String, subtitle: String?, body: String, userInfo: [String: String], soundName: String?, identifier: String
    ) async -> NativeAgentNotificationPostResult {
        let notificationTitle = NotificationDefaults.title(title)
        var settings = await notificationSettings()
        var authError: String?
        if settings.authorizationStatus == .notDetermined {
            authError = await requestAuthorizationError()
            settings = await notificationSettings()
        }

        let visibleAlertsEnabled = settings.alertSetting == .enabled
        guard [.authorized, .provisional].contains(settings.authorizationStatus) else {
            return NativeAgentNotificationPostResult(
                identifier: identifier,
                posting: .unauthorized(authError
                    ?? "NativeAgent does not have permission to show notifications. Open System Settings > Notifications > NativeAgent to allow them."),
                visibleAlertsEnabled: false,
                authorizationStatus: string(settings.authorizationStatus),
                alertSetting: string(settings.alertSetting),
                soundSetting: string(settings.soundSetting),
                badgeSetting: string(settings.badgeSetting)
            )
        }

        guard !Task.isCancelled else {
            return NativeAgentNotificationPostResult(identifier: identifier, posting: .cancelled(CancellationError().localizedDescription),
                visibleAlertsEnabled: visibleAlertsEnabled, authorizationStatus: string(settings.authorizationStatus),
                alertSetting: string(settings.alertSetting), soundSetting: string(settings.soundSetting), badgeSetting: string(settings.badgeSetting))
        }
        let addError = await addNotification(
            identifier: identifier, title: notificationTitle, subtitle: subtitle, body: body,
            category: NativeAgentNotificationActions.category(for: userInfo),
            userInfo: userInfo, soundName: soundName
        )
        if let addError {
            return NativeAgentNotificationPostResult(
                identifier: identifier,
                posting: .addFailed(addError),
                visibleAlertsEnabled: visibleAlertsEnabled,
                authorizationStatus: string(settings.authorizationStatus),
                alertSetting: string(settings.alertSetting),
                soundSetting: string(settings.soundSetting),
                badgeSetting: string(settings.badgeSetting)
            )
        }

        return NativeAgentNotificationPostResult(
            identifier: identifier,
            posting: .accepted,
            visibleAlertsEnabled: visibleAlertsEnabled,
            authorizationStatus: string(settings.authorizationStatus),
            alertSetting: string(settings.alertSetting),
            soundSetting: string(settings.soundSetting),
            badgeSetting: string(settings.badgeSetting)
        )
    }
}

public enum NativeAgentNotifications {
    static let soundEvidence = "macos/notification_sound"
    private static let delivery = Mutex<(stopped: Bool, posts: [UUID: Task<Void, Never>], watch: Task<Void, Never>?)>((false, [:], nil))

    public static func keepDeliveryWatch(_ task: Task<Void, Never>) {
        delivery.withLock { state in
            guard !state.stopped, state.watch == nil else { task.cancel(); return }
            state.watch = task
        }
    }

    public static func shutdown() {
        delivery.withLock { state in
            state.stopped = true
            state.watch?.cancel()
            state.watch = nil
            for post in state.posts.values { post.cancel() }
        }
    }

    public static func postMessage(title: String, subtitle: String? = nil, body: String, soundName: String? = nil, router: AttentionRouter,
                                   turn: Turn?) async -> NativeAgentNotificationPostResult {
        let id = "mac_notify:" + UUID().uuidString.lowercased()
        guard !Task.isCancelled else {
            return .from(.notDelivered(reason: "The notification was cancelled before admission"), id: id)
        }
        let finished = ContinuationOnce<NativeAgentNotificationPostResult>()
        let task = Task {
            do {
                let matter = Matter(id: id, form: .words, from: "mac_notify", title: title, subtitle: subtitle, summary: body,
                    open: turn.flatMap { SessionConversation.personLink($0.verifiedSessionID, dataRoot: $0.dataRoot) },
                    evidence: soundName.map { [.init(source: soundEvidence, id: $0)] } ?? [], requested: Unasked.requested("notify.mac", in: turn))
                let outcome = try await router.tell(matter, reach: .pinned(.mac, from: nil), turn: turn)
                if let post = outcome.macPost {
                    finished.resume(post)
                    return
                }
                guard let verdict = outcome.destinationOutcomes["mac"] else {
                    finished.resume(.from(.suppressed(preference: Unasked.id), id: id))
                    return
                }
                finished.resume(.from(verdict, id: id))
            } catch let failure as MacNotificationSettlementFailure {
                finished.resume(failure.result)
            } catch {
                finished.resume(.from(.unknown(sent: true, reason: error.localizedDescription), id: id))
            }
        }
        return await finished.wait(cancellingWith: .from(.unknown(sent: true,
            reason: "Waiting on the matter's Mac delivery was cancelled; its door retains the outcome"), id: id),
            onCancel: { task.cancel() })
    }

    public static func reportActivityIssue(_ issue: UUID, title: String, body: String) {
        let root = PersistenceCore.defaultDataRoot()
        Task {
            do {
                let matter = Matter(id: "activity:" + issue.uuidString, form: .wentWrong, from: "activity",
                    title: title, summary: body, open: "page:trust/trust.activity_capture")
                try await ForPerson.at(root).tell(matter, doors: [.mac])
            } catch {
                nativeLog("Activity issue could not be filed: %@", error.localizedDescription)
            }
        }
    }

    public static func post(title: String, body: String, userInfo: [String: String] = [:]) {
        delivery.withLock { state in
            guard !state.stopped else { return }
            let id = UUID()
            state.posts[id] = Task {
                let result = await banner(title: title, body: body, userInfo: userInfo, identifier: UUID().uuidString.lowercased())
                if let error = result.error {
                    let uncertain: Bool
                    if case .unknown = result.notificationOutcome { uncertain = true } else { uncertain = false }
                    let failed = Experience(id: "macos.notification:" + result.identifier, kind: .act,
                        outcome: .init(domain: "macos.notifications", status: result.status,
                            effects: result.posted ? .occurred : uncertain ? .unknown : Experience.Effects.none),
                        face: .init(words: error, artifacts: []))
                    await ExperienceStore.record(PersistenceCore.defaultDataRoot(), failed.id, [.begin(failed)]).value
                }
                _ = delivery.withLock { $0.posts.removeValue(forKey: id) }
            }
        }
    }

    static func banner(title: String, subtitle: String? = nil, body: String, userInfo: [String: String], soundName: String? = nil, identifier: String,
                       dataRoot: URL = PersistenceCore.defaultDataRoot()) async -> NativeAgentNotificationPostResult {
        guard !Task.isCancelled else {
            return .from(.notDelivered(reason: "The banner was cancelled before admission"), id: identifier)
        }
        let finished = ContinuationOnce<NativeAgentNotificationPostResult>()
        let operation = UUID()
        let task: Task<Void, Never>? = delivery.withLock { state in
            guard !state.stopped else { return nil }
            let task = Task {
                var info = userInfo
                info["eventId"] = info["eventId"] ?? identifier
                if let session = info["sessionId"] { info[NativeAgentNotificationActions.sessionKey] = session }
                if let handle = info["taskId"] { info[NativeAgentNotificationRoute.deskHandleKey] = handle }
                if info["source"] == "mac_notify", info[NativeAgentNotificationActions.sessionKey] == nil {
                    info[NativeAgentNotificationActions.newConversationKey] = "true"
                }
                var sound = soundName
                if info["source"] == "inbox_digest" {
                    info[NativeAgentNotificationRoute.pageKey] = "inbox"
                } else if userInfo["eventId"] == identifier {
                    do {
                        guard let matter = try await ForPerson.at(dataRoot).matter(identifier) else { throw CocoaError(.fileReadNoSuchFile) }
                        if let open = matter.face?.row?.open, open.hasPrefix("page:") {
                            info[NativeAgentNotificationRoute.pageKey] = String(open.dropFirst(5))
                        }
                        if let open = matter.face?.row?.open, open.hasPrefix("card:") {
                            info[NativeAgentNotificationRoute.cardKey] = String(open.dropFirst(5))
                        }
                        if let open = matter.face?.row?.open, open.hasPrefix("chat:"),
                           let said = matter.evidence.first(where: { $0.source == Matter.messages(String(open.dropFirst(5))) }) {
                            info[NativeAgentNotificationRoute.messageKey] = said.id
                        }
                        if let requested = matter.evidence.first(where: { $0.source == soundEvidence }) { sound = requested.id }
                    } catch {
                        finished.resume(.from(.notDelivered(reason: error.localizedDescription), id: identifier))
                        _ = delivery.withLock { $0.posts.removeValue(forKey: operation) }
                        return
                    }
                }
                var result = await postAccepted(title: title, subtitle: subtitle, body: body, userInfo: info, soundName: sound, identifier: identifier)
                if result.posted, userInfo["eventId"] == identifier {
                    do {
                        try await settle {
                            try await ForPerson.at(dataRoot).accepted(identifier, .mac,
                                evidence: .init(source: "macos/notifications", id: identifier))
                        }
                    } catch {
                        result = result.receiptUnavailable(error)
                    }
                }
                finished.resume(result)
                _ = delivery.withLock { $0.posts.removeValue(forKey: operation) }
            }
            state.posts[operation] = task
            return task
        }
        guard let task else { return .from(.notDelivered(reason: "Engine shutdown; banner not admitted"), id: identifier) }
        return await finished.wait(cancellingWith: .from(.unknown(sent: true,
                reason: "Waiting on macOS notification acceptance was cancelled; OS acceptance remains unconfirmed"), id: identifier),
                onCancel: { task.cancel() })
    }

    static func withdraw(_ matters: Set<String>) async {
        let center = UNUserNotificationCenter.current()
        let shown: [String] = await withCheckedContinuation { continuation in
            center.getDeliveredNotifications { continuation.resume(returning: $0.map(\.request.identifier)) }
        }
        let settled = shown.filter(matters.contains)
        if !settled.isEmpty { center.removeDeliveredNotifications(withIdentifiers: settled) }
    }

    public static func notificationSettings() async -> UNNotificationSettings {
        await UNUserNotificationCenter.current().notificationSettings()
    }

    public static func requestAuthorizationError() async -> String? {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { _, error in
                continuation.resume(returning: error?.localizedDescription)
            }
        }
    }

    public static func addNotification(
        identifier: String, title: String, subtitle: String? = nil, body: String, category: String,
        userInfo: [String: String], soundName: String?
    ) async -> String? {
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle { content.subtitle = subtitle }
        content.body = body
        content.categoryIdentifier = category
        content.sound = soundName.flatMap {
            $0.isEmpty ? nil : UNNotificationSound(named: UNNotificationSoundName(rawValue: $0))
        } ?? .default
        if !userInfo.isEmpty { content.userInfo = userInfo }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        return await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().add(request) { error in
                continuation.resume(returning: error?.localizedDescription)
            }
        }
    }

    private static func string(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:
            return "not_determined"
        case .denied:
            return "denied"
        case .authorized:
            return "authorized"
        case .provisional:
            return "provisional"
        case .ephemeral:
            return "ephemeral"
        @unknown default:
            return "unknown"
        }
    }

    private static func string(_ setting: UNNotificationSetting) -> String {
        switch setting {
        case .notSupported:
            return "not_supported"
        case .disabled:
            return "disabled"
        case .enabled:
            return "enabled"
        @unknown default:
            return "unknown"
        }
    }

}
