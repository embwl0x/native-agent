import DeskCore
import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import MacNerves
// Blueprint: | `AttentionRouter.swift` | Reserve attention deliveries and private helper reports in flight and settle their outcomes |

public actor AttentionRouter {
    public typealias PhoneSender = @Sendable ([String: String]) async throws -> MobileNotificationDeliveryReceipt
    let dataRoot: URL
    let delivery: AttentionDeliveryPorts
    private var inFlight: [String: Task<AttentionOutcome, Error>] = [:]
    var releasing: ScopedWaiter?
    var stopped = false
    struct ScannedResultFile: Sendable {
        let stamp: SnapshotTailOpLog.FileStamp
        let pending: [(row: HistoryChatMessage, intent: [String: JSONValue])]
    }
    var postingBriefs: [URL: Task<Void, Error>] = [:]
    var scannedResultFiles: [URL: ScannedResultFile] = [:]
    var cachedMessagesDir: (url: URL, stamp: SnapshotTailOpLog.FileStamp, paths: [URL])?
    var withdrawn: Set<String>?

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot(), delivery: AttentionDeliveryPorts) {
        self.dataRoot = dataRoot
        self.delivery = delivery
    }

    public func shutdown() async {
        stopped = true
        for report in Array(postingBriefs.values) { _ = await report.result }
        while !inFlight.isEmpty {
            let pending = Array(inFlight.values)
            for task in pending { task.cancel() }
            for task in pending { _ = await task.result }
        }
    }

    private static func awaitTransport<Value: Sendable>(
        cancellingWith cancelled: @autoclosure @escaping @Sendable () -> Value,
        _ operation: @escaping @Sendable () async -> Value
    ) async -> Value {
        guard !Task.isCancelled else { return cancelled() }
        let once = ContinuationOnce<Value>()
        let task = Task.detached(priority: .utility) {
            _ = once.resume(await operation())
        }
        return await once.wait(cancellingWith: cancelled(), onCancel: { task.cancel() })
    }

    public enum Reach: Sendable, Equatable {
        case inbox
        case person(from: AttentionOrigin?)
        case pinned(AttentionDelivery, from: AttentionOrigin?)
    }

    @discardableResult
    public func tell(_ matter: Matter, reach: Reach, at date: Date = Date(), turn: Turn?, retrying: Bool = true) async throws -> AttentionOutcome {
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        let doors = Self.doors(reach)
        guard try await ForPerson.at(dataRoot).tell(matter, doors: doors, steeredBy: turn?.steeringStamp() ?? ["unrecorded"]) != .settled, !doors.isEmpty else { return try await outcome(matter.id) }
        guard let filed = try await ForPerson.at(dataRoot).matter(matter.id) else { throw CocoaError(.fileReadNoSuchFile) }
        if ForPerson.filedQuietly(filed) { return try await outcome(matter.id) }
        let end: Date?
        do { end = try Self.held(filed, at: date, dataRoot: dataRoot) }
        catch {
            let failure = error as? ToolFailureError
            throw ToolFailureError("Matter \(matter.id) is recorded and still owed; this call admitted no send. " + error.localizedDescription,
                effects: .occurred, owner: failure?.owner, code: failure?.code,
                instruction: failure?.instruction, recovery: failure?.recovery)
        }
        if end != nil { return try await outcome(matter.id, at: date) }
        return try await deliver(matter.id, retrying: retrying)
    }

    func deliver(_ id: String, retrying: Bool, telling others: [Experience] = []) async throws -> AttentionOutcome {
        if let task = inFlight[id] { return try await task.value }
        guard !stopped else { throw CancellationError() }
        let task = Task {
            defer { self.inFlight[id] = nil }
            return try await self.send(id, retrying: retrying, telling: others)
        }
        inFlight[id] = task
        return try await task.value
    }

    private func send(_ id: String, retrying: Bool, telling others: [Experience]) async throws -> AttentionOutcome {
        let forPerson = ForPerson.at(dataRoot)
        guard let matter = try await forPerson.matter(id) else { throw CocoaError(.fileReadNoSuchFile) }
        let digest: Bool
        if case .onReturn = matter.notice { digest = true } else { digest = false }
        let visit = digest ? visitDoor(matter) : nil
        if digest, visit == nil { return try await outcome(id) }
        let payload = try PersonPayload(matter)
        var verdicts: [String: NotificationDeliveryOutcome] = [:]
        let carrying = CarriedFile.path(matter)
        var receipt: MobileNotificationDeliveryReceipt?
        var macPost: NativeAgentNotificationPostResult?
        let place = Place(matter, delivery: delivery, dataRoot: dataRoot)
        let doors = try matter.owes.filter { $0.key.hasPrefix("deliver:") && !$0.value.phase.isSettled }.map { key, owed in
            guard let door = Door(address: owed.to) else {
                throw ToolFailureError("Matter \(id) names an unreadable delivery door: \(key).", effects: .none,
                    owner: "experiences:" + id, code: "delivery_door_unavailable")
            }
            return door
        }.sorted { Self.order($0) < Self.order($1) }
        if let visit {
            try await forPerson.cancelUnstarted(id, visit == .phone ? .mac : .phone)
        }
        for door in doors {
            guard !stopped, !Task.isCancelled else { throw CancellationError() }
            if case .conversation = door { continue }
            guard let now = try await forPerson.matter(id) else { throw CocoaError(.fileReadNoSuchFile) }
            guard ForPerson.known(now) == nil else { break }
            guard try Unasked.current(now, at: dataRoot) else {
                try await forPerson.retireNotice(now)
                break
            }
            if digest, door != visit { continue }
            switch digest ? Way.ring : Self.way(now, door, place: place) {
            case .ring: break
            case .wait: continue
            case .letGo:
                try await forPerson.cancelUnstarted(id, door)
                continue
            }
            if let preference = Self.suppression(door) {
                if digest {
                    for other in others { try await forPerson.retireNotice(other, because: .cancelled) }
                }
                if try await forPerson.cancelUnstarted(id, door) {
                    verdicts[door.surface] = .suppressed(preference: preference)
                }
                continue
            }
            if case .telegram(let chat, _) = door, let approval = Self.approval(matter), try await promptDelivered(approval, chat: chat) {
                try await forPerson.accepted(id, door, evidence: .init(source: Matter.approvals, id: approval))
                continue
            }
            guard !stopped, !Task.isCancelled else { throw CancellationError() }
            guard let attempt = try await forPerson.reserve(id, door, retrying: retrying), try await forPerson.started(attempt) else { continue }
            var carried: [ForPerson.Attempt] = [], failures: [String] = []
            for other in door == .phone || digest ? others : [] {
                if Task.isCancelled || stopped { break }
                do {
                    guard try Unasked.current(other, at: dataRoot) else {
                        try await forPerson.retireNotice(other)
                        continue
                    }
                    if digest {
                        guard visitDoor(other) == door else { continue }
                        try await forPerson.cancelUnstarted(other.id, door == .phone ? .mac : .phone)
                    }
                    if let also = try await forPerson.reserve(other.id, door, retrying: retrying),
                       try await forPerson.started(also) { carried.append(also) }
                } catch { failures.append(other.id + ": " + error.localizedDescription) }
            }
            let summary = carried.isEmpty ? "I left you an update in Inbox." : "I left you \(carried.count + 1) updates in Inbox."
            let verdict: NotificationDeliveryOutcome
            var file: CarriedFile?
            if stopped || Task.isCancelled {
                verdict = .notDelivered(reason: "Cancelled before dispatch.")
            } else {
                switch door {
                case .phone:
                    let info = Self.phoneInfo(matter, payload: payload, digest: digest, others: others, carried: carried)
                    let sendPhone = delivery.phone
                    let sent = await Self.awaitTransport(
                        cancellingWith: AttentionDeliveryPorts.PhoneResult(
                            outcome: .unknown(sent: true, reason: "Notification delivery was cancelled before the peer confirmed it."),
                            receipt: nil
                        )
                    ) {
                        await sendPhone(info)
                    }
                    (receipt, verdict) = (sent.receipt, sent.outcome)
                case .mac:
                    var info = Self.notificationInfo(matter, payload: payload, door: door, digest: digest)
                    info["eventId"] = id
                    let post = await NativeAgentNotifications.banner(title: digest ? NotificationDefaults.agentDisplayName(dataRoot: dataRoot) : payload.title,
                        subtitle: digest ? nil : payload.subtitle, body: digest ? summary : matter.isReminder ? "" : payload.summary,
                        userInfo: info, identifier: id, dataRoot: dataRoot)
                    macPost = post
                    verdict = post.notificationOutcome
                case .telegram, .slack:
                    let sent = await sendConversation(matter, door, payload: payload, carrying: carrying)
                    (verdict, file) = (sent.outcome, sent.file)
                case .conversation:
                    continue
                }
            }
            let evidence = carrying.flatMap { file?.evidence(of: $0) }
            let phase: ObligationPhase
            do { phase = try Self.phase(verdict) }
            catch {
                phase = .outcomeUnknown
                failures.append(error.localizedDescription)
            }
            let results = await settle { [carried] in
                var errors: [String] = []
                for item in [attempt] + carried {
                    let link = item == attempt ? evidence : Experience.Ref(source: ForPerson.sharedAlert, id: id)
                    do { try await forPerson.finished(item, phase, evidence: link) }
                    catch { errors.append(item.matter + ": " + error.localizedDescription) }
                }
                return errors
            }
            if !results.isEmpty, door == .mac, let macPost, macPost.posted {
                throw MacNotificationSettlementFailure(result: macPost.receiptUnavailable(PersistenceCoreError.ioFailure(results.joined(separator: "\n"))))
            }
            failures.append(contentsOf: results)
            if !failures.isEmpty { throw PersistenceCoreError.ioFailure(failures.joined(separator: "\n")) }
            try Task.checkCancellation()
            verdicts[door.surface] = verdict
        }
        if let macPost, macPost.settlementFailed { throw MacNotificationSettlementFailure(result: macPost) }
        do { return try await outcome(id, now: verdicts, receipt: receipt, macPost: macPost) }
        catch {
            if let macPost, macPost.posted { throw MacNotificationSettlementFailure(result: macPost.receiptUnavailable(error)) }
            throw error
        }
    }

    func outcome(_ id: String, at date: Date = Date(), now verdicts: [String: NotificationDeliveryOutcome] = [:],
                 receipt: MobileNotificationDeliveryReceipt? = nil,
                 macPost: NativeAgentNotificationPostResult? = nil) async throws -> AttentionOutcome {
        guard let matter = try await ForPerson.at(dataRoot).matter(id) else { throw CocoaError(.fileReadNoSuchFile) }
        var outcomes = verdicts
        var files: [String: CarriedFile] = [:]
        let carries = CarriedFile.path(matter) != nil
        for (key, owed) in matter.owes where key.hasPrefix("deliver:") {
            guard let door = Door(address: owed.to) else {
                throw ToolFailureError("Matter \(id) names an unreadable delivery door: \(key).", effects: .unknown,
                    owner: "experiences:" + id, code: "delivery_door_unavailable")
            }
            if carries, owed.phase == .accepted {
                files[door.surface] = door == .phone || door == .mac ? .stays : CarriedFile(owed.evidence)
            }
            guard outcomes[door.surface] == nil else { continue }
            switch owed.phase {
            case .accepted: outcomes[door.surface] = .delivered
            case .letGo:
                guard let reason = owed.reason else {
                    throw ToolFailureError("Matter \(id) has no reason for letting go its \(door.surface) door.", effects: .unknown,
                        owner: "experiences:" + id, code: "delivery_reason_unavailable")
                }
                outcomes[door.surface] = .suppressed(preference: reason.rawValue)
            case .owed:
                outcomes[door.surface] = if let end = try? Self.held(matter, at: date, dataRoot: dataRoot) { .deferred(until: end) }
                    else { .waiting }
            case .preDispatchFailed:
                outcomes[door.surface] = .notDelivered(reason: "the door failed before dispatch")
            case .rejected: outcomes[door.surface] = .notDelivered(reason: "the door refused it")
            case .reserved, .dispatchStarted, .outcomeUnknown:
                outcomes[door.surface] = .unknown(sent: owed.phase != .reserved, reason: "the door has not confirmed it")
            }
        }
        return AttentionOutcome(matterID: id, receipt: receipt, destinationOutcomes: outcomes, macPost: macPost,
            filedQuietly: ForPerson.filedQuietly(matter), files: files)
    }

    static func phase(_ verdict: NotificationDeliveryOutcome) throws -> ObligationPhase {
        switch verdict {
        case .delivered: .accepted
        case .notDelivered: .rejected
        case .unknown: .outcomeUnknown
        case .suppressed: .letGo
        case .deferred, .waiting:
            throw ToolFailureError("A transport returned a hold after dispatch started. Inspect its receipt before another send.",
                effects: .unknown, owner: "experiences", code: "delivery_phase_unavailable", recovery: .reconcile)
        }
    }

    static func suppression(_ door: Door) -> String? {
        switch door {
        case .phone: return NotificationChannelPreference.push() ? nil : NotificationChannelPreference.pushKey
        case .telegram: return NotificationChannelPreference.telegram() ? nil : NotificationChannelPreference.telegramKey
        case .mac: return NotificationChannelPreference.inApp() ? nil : NotificationChannelPreference.inAppKey
        case .slack, .conversation: return nil
        }
    }

    static func approval(_ matter: Experience) -> String? {
        matter.evidence.first { $0.source == Matter.approvals }?.id
    }

    private struct PersonPayload {
        let title: String
        let subtitle: String?
        let summary: String
        let words: String
        let from: String
        let open: String?

        init(_ matter: Experience) throws {
            guard let face = matter.face, let row = face.row, let summary = row.detail, let from = face.from,
                  !row.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolFailureError("Matter \(matter.id) has no complete user-facing payload.", effects: .none,
                    owner: "experiences:" + matter.id, code: "person_payload_unavailable",
                    instruction: "Its owner must commit its title, summary, words and source before delivery.", recovery: .reconcile)
            }
            title = row.title
            subtitle = face.subtitle
            self.summary = summary
            words = face.words
            self.from = from
            open = row.open
        }
    }

    private static func phoneInfo(_ matter: Experience, payload: PersonPayload, digest: Bool,
                                  others: [Experience], carried: [ForPerson.Attempt]) -> [String: String] {
        var info = notificationInfo(matter, payload: payload, door: .phone, digest: digest || !carried.isEmpty)
        if !carried.isEmpty {
            let told = Set(carried.map(\.matter))
            info["count"] = String(carried.count + 1)
            if !digest, payload.from == answer, others.allSatisfy({ !told.contains($0.id) || $0.face?.from == answer }) {
                info["kind"] = "answers"
            }
        } else if !digest, matter.isReminder {
            let once = matter.evidence.first { $0.source == "queue-occurrence" }
            info["due"] = once.flatMap { MyQueueCarried.occurrenceDate($0.id) }.map(NativeTimestampFormat.plainZulu)
        }
        return info
    }

    static func answerID(_ matter: Experience, in session: String) -> String? {
        guard written.contains(matter.face?.from ?? "") else { return nil }
        return matter.evidence.first { $0.source == Matter.messages(session) }?.id
    }

    private static func notificationInfo(_ matter: Experience, payload: PersonPayload, door: Door, digest: Bool) -> [String: String] {
        var info = ["eventId": ForPerson.phoneEvent(matter.id), "source": payload.from, "screen": "inbox"]
        if digest { info["source"] = "inbox_digest"; return info }
        info["itemId"] = matter.id
        if door == .phone && matter.isReminder { return info }
        if let approval = approval(matter) {
            info[BridgeMessage.shownRequestKey] = matter.face?.shown
            if door == .phone { return info }
            (info["screen"], info["approvalId"]) = ("approvals", approval)
        }
        switch payload.open.flatMap(FaceLink.init) {
        case .chat(let session):
            (info["screen"], info["sessionId"]) = ("chat", session)
            info["messageId"] = answerID(matter, in: session)
        case .page("desk", let handle?): (info["screen"], info["taskId"]) = ("desk", handle)
        default: break
        }
        if matter.face?.row?.tone == .failed { info["urgency"] = "urgent" }
        return info
    }

    private func promptDelivered(_ approval: String, chat: String) async throws -> Bool {
        try await ApprovalInbox(root: dataRoot).get(approval).chatCard?.objectValue?["telegram_prompt_delivered:\(chat)"] == .bool(true)
    }

    private func sendConversation(_ matter: Experience, _ door: Door, payload: PersonPayload,
                                  carrying file: String?) async -> AttentionDeliveryPorts.Sent {
        let text = Self.telegramText(title: payload.title, body: payload.words)
        let root = dataRoot
        switch door {
        case .telegram(let place, let topic):
            guard let chat = Int(place) else { return .init(.notDelivered(reason: "Telegram door has no valid chat id")) }
            if matter.owes["decide"] != nil, let approvalID = Self.approval(matter) ?? (matter.id.hasPrefix("interaction:") ? matter.id : nil) {
                let sendApproval = delivery.telegramApproval
                return await Self.awaitTransport(
                    cancellingWith: .init(.unknown(sent: true, reason: "Notification delivery was cancelled before the peer confirmed it."))
                ) {
                    .init(await sendApproval(approvalID, chat, root))
                }
            }
            do {
                guard let config = try TelegramConfig.loadSavedConfiguration(dataRoot: root),
                      config.enabled, !config.botToken.isEmpty else { return .init(.notDelivered(reason: "Telegram is not configured")) }
                let thread = topic.flatMap(Int.init)
                guard topic == nil || thread != nil else { return .init(.notDelivered(reason: "Telegram door has an invalid topic id")) }
                let token = config.botToken
                let destination = TelegramDestination(chatId: chat, threadId: thread)
                let sendTelegram = delivery.telegram
                return await Self.awaitTransport(
                    cancellingWith: .init(.unknown(sent: true, reason: "Notification delivery was cancelled before the peer confirmed it."))
                ) {
                    await sendTelegram(token, destination, text, file)
                }
            } catch { return .init(.notDelivered(reason: error.localizedDescription)) }
        case .slack(let channel, let thread):
            var input: [String: JSONValue] = ["channel": .string(channel), "text": .string(text)]
            if let thread { input["thread_ts"] = .string(thread) }
            let payloadInput = input
            let sendSlack = delivery.slack
            return await Self.awaitTransport(
                cancellingWith: .init(.unknown(sent: true, reason: "Notification delivery was cancelled before the peer confirmed it."))
            ) {
                await sendSlack(payloadInput, file, root)
            }
        case .phone, .mac, .conversation:
            return .init(.notDelivered(reason: "No transport reaches this door from the router"))
        }
    }

    static func telegramText(title: String, body: String) -> String {
        let head = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.isEmpty { return tail }
        if tail.isEmpty || tail == head { return head }
        return head + "\n\n" + tail
    }

    public nonisolated static func stableDigest(_ value: String) -> String {
        SHA256Hex.of(utf8: value, prefixBytes: 12)
    }
}
