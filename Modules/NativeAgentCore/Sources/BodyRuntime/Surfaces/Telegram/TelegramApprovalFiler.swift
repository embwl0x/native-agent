import SenseCore
import Foundation
import Synchronization
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `TelegramApprovalFiler.swift` | Telegram prompt transactions, buttons, answers and delivery receipts. |

public actor TelegramApprovalFiler: NonBlockingApprovalFiler, TelegramApprovalHandling {
    private var promptDeliveries: [String: Task<Void, Error>] = [:]
    private struct Delivery: Codable, Sendable, Equatable {
        enum State: String, Codable, Sendable { case dispatching, sent, settled }
        var state: State
        var receipt: [String: JSONValue]?
        var editFailure: String?
    }
    private var returnedDeliveries: [String: Delivery] = [:]

    private static func deliveries(_ dataRoot: URL) -> Kept<[String: Delivery]> {
        .at(dataRoot.appendingPathComponent("workflows/approvals/telegram-deliveries.json"), empty: [:], form: .json { rows in
            for (key, row) in rows where row.state != .dispatching && row.receipt == nil {
                throw NSError(domain: "TelegramApprovalDelivery", code: 422, userInfo: [
                    NSLocalizedDescriptionKey: "Telegram delivery \(key) has no returned receipt; repair its delivery ledger before continuing."
                ])
            }
        })
    }

    static func deliveryIssues(dataRoot: URL) throws -> [String: String] {
        try deliveries(dataRoot).read().compactMapValues(\.editFailure)
    }

    func noteEdit(_ key: String, issue: String?) throws {
        try Self.deliveries(dataRoot).edit { rows in
            rows[key]?.editFailure = issue
        }
    }

    private func saveDelivery(_ row: Delivery, key: String) throws {
        try Self.deliveries(dataRoot).edit { $0[key] = row }
    }

    private func removeDelivery(key: String) throws {
        try Self.deliveries(dataRoot).edit { $0[key] = nil }
    }

    private func deliverOnce(key: String,
        send: () async throws -> [String: JSONValue],
        saveReceipt: ([String: JSONValue]) async throws -> Void
    ) async throws {
        let saved: Delivery?
        if let returned = returnedDeliveries[key] { saved = returned }
        else { saved = try Self.deliveries(dataRoot).read()[key] }
        let receipt: [String: JSONValue]
        if let saved {
            guard saved.state != .dispatching, let returned = saved.receipt else {
                throw NSError(domain: "TelegramApprovalDelivery", code: 409, userInfo: [
                    NSLocalizedDescriptionKey: """
                        Telegram delivery \(key) was dispatched but its outcome is unknown. Check the destination before resolving this delivery; \
                        automatic resend is refused.
                        """
                ])
            }
            if saved.state == .settled { return }
            receipt = returned
        } else {
            try saveDelivery(.init(state: .dispatching), key: key)
            do { receipt = try await send() }
            catch where TelegramAPIFailure.isKnownNotDelivered(error) {
                try removeDelivery(key: key)
                throw error
            }
            returnedDeliveries[key] = .init(state: .sent, receipt: receipt)
        }
        try saveDelivery(.init(state: .sent, receipt: receipt), key: key)
        try await saveReceipt(receipt)
        try Self.deliveries(dataRoot).edit { $0[key]?.state = .settled }
        returnedDeliveries[key] = nil
    }

    private func saveInteractionReceipt(_ fields: [String: JSONValue], id: String, dataRoot: URL) async throws {
        guard let chat = fields["telegram_chat_id"]?.stringValue, let message = fields["telegram_message_id"]?.stringValue,
              let matter = try await ApprovalChatCards.interactionMatter(id, dataRoot: dataRoot),
              let owed = matter.owes[Door.telegram(chat: "", thread: nil).key],
              let door = Door(address: owed.to), case .telegram(let destination, _) = door, destination == chat else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try await acceptPrompt(matter.id, door: door, message: message, dataRoot: dataRoot)
    }

    private func acceptPrompt(_ id: String, door: Door, message: String, dataRoot: URL) async throws {
        let forPerson = ForPerson.at(dataRoot)
        let evidence = Experience.Ref(source: door.address, id: message)
        try await forPerson.accepted(id, door, evidence: evidence)
        let owed = try await forPerson.matter(id)?.owes[door.key]
        guard owed?.evidence == evidence || (owed?.phase == .letGo && owed?.to == door.address && !id.hasPrefix("interaction:")) else {
            let words = "The prompt returned, but its door did not retain the receipt. Recover the returned result; do not resend."
            throw NotificationDeliveryFailure(.unknown(sent: true, reason: words), words)
        }
    }

    private func saveApprovalReceipt(_ fields: [String: JSONValue], id: String, door: Door) async throws {
        guard case .telegram(let chat, _) = door, fields[Self.promptReceipt + chat] == .bool(true),
              let message = fields["messageId"]?.stringValue, let number = Int(message), number > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try await acceptPrompt(id, door: door, message: message, dataRoot: dataRoot)
        let approvals = ApprovalInbox(root: dataRoot)
        try await approvals.markChatCard(id, fields)
        let record = try await approvals.get(id)
        if record.state.isTerminal { enqueueSettlement(.approval(record)) }
    }

    private func recoverApprovals() async {
        do {
            let records = try await ApprovalInbox(root: dataRoot).list(filter: .all)
            var rows = try Self.deliveries(dataRoot).read()
            rows.merge(returnedDeliveries) { _, returned in returned }
            let returned = rows.filter { $0.value.state == .sent && $0.key.hasPrefix("approval:") }
            for record in records {
                guard !Task.isCancelled else { return }
                let prefix = "approval:" + record.id + ":"
                for key in returned.keys where key.hasPrefix(prefix) {
                    do {
                        guard let owed = try await ForPerson.at(dataRoot).matter(record.id)?.owes[Door.telegram(chat: "", thread: nil).key],
                              let door = Door(address: owed.to), case .telegram(let chat, _) = door, key == prefix + chat else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        try await deliverOnce(key: key, send: { throw CocoaError(.fileReadCorruptFile) }, saveReceipt: { fields in
                            try await self.saveApprovalReceipt(fields, id: record.id, door: door)
                        })
                    } catch { await deliveryFault(error) }
                }
                if record.state.isTerminal, record.chatCard?.objectValue?["messageId"] != nil {
                    enqueueSettlement(.approval(record))
                }
            }
        } catch { await deliveryFault(error) }
    }

    func recoverInteractionReceipt(id: String, dataRoot: URL) async throws {
        var rows = try Self.deliveries(self.dataRoot).read()
        rows.merge(returnedDeliveries) { _, returned in returned }
        for (key, row) in rows where key.hasPrefix("interaction:" + id + ":") && row.state != .settled {
            try await deliverOnce(key: key, send: {
                throw NSError(domain: "TelegramApprovalDelivery", code: 409, userInfo: [
                    NSLocalizedDescriptionKey: "Receipt recovery has no returned send result; no prompt was sent."
                ])
            }, saveReceipt: { fields in
                try await self.saveInteractionReceipt(fields, id: id, dataRoot: dataRoot)
            })
        }
    }
    private var promptFlights: [UUID: Task<String, Error>] = [:]
    private var acceptingPassiveDelivery = true
    private var decisions: Task<Void, Never>?
    private var recoveryID: UUID?
    private var recoveryTask: Task<Void, Never>?

    static let promptReceipt = "telegram_prompt_delivered:"

    public func startApprovalDelivery(reconnected: Bool) {
        guard !Task.isCancelled, decisions == nil || reconnected else { return }
        if decisions == nil {
            acceptingPassiveDelivery = true
            interactions.telegramFiler.withLock { $0 = self }
            decisions = Task {
                let events = await ApprovalLifecycleBus.shared.events()
                guard !Task.isCancelled else { return }
                recoverCopies()
                for await event in events where event.phase == .resolved {
                    guard !Task.isCancelled else { return }
                    if event.record.chatCard?.objectValue?["messageId"] != nil { enqueueSettlement(.approval(event.record)) }
                }
            }
        } else {
            recoverCopies()
        }
    }

    private func recoverCopies() {
        let previous = recoveryTask
        let identity = UUID()
        recoveryID = identity
        recoveryTask = Task {
            await previous?.value
            if !Task.isCancelled { await recoverApprovals() }
            if !Task.isCancelled { await ApprovalChatCards.promptPendingInteractions(dataRoot: dataRoot, telegram: self) }
            await settle { [self] in await retireRecovery(identity) }
        }
    }

    private func retireRecovery(_ id: UUID) {
        if recoveryID == id { recoveryTask = nil; recoveryID = nil }
    }

    public func stopApprovalDelivery() async {
        acceptingPassiveDelivery = false
        decisions?.cancel()
        decisions = nil
        recoveryTask?.cancel()
        interactions.telegramFiler.withLock { if $0 === self { $0 = nil } }
        let recovery = recoveryTask
        let flights = Array(promptFlights.values)
        let deliveries = Array(promptDeliveries.values)
        await settle { [self] in
            await recovery?.value
            for flight in flights { _ = await flight.result }
            for delivery in deliveries { _ = await delivery.result }
            await drainSettlements()
        }
    }

    private func drainSettlements() async {
        for delivery in settlements.values { await delivery.value }
    }

    private var settlements: [String: Task<Void, Never>] = [:]
    private var changed: [String: Copy] = [:]

    func enqueueSettlement(_ copy: Copy) {
        guard acceptingPassiveDelivery else { return }
        let key = copy.matterID
        if settlements[key] != nil {
            changed[key] = copy
            return
        }
        settlements[key] = Task {
            await settle { [self] in await finishSettlement(copy) }
        }
    }

    private func finishSettlement(_ copy: Copy) async {
        let key = copy.matterID
        var next: Copy? = copy
        while let current = next {
            do { try await settleCopy(current) }
            catch { await deliveryFault(error) }
            next = changed.removeValue(forKey: key)
        }
        settlements[key] = nil
    }

    public typealias PromptSender = @Sendable (
        _ token: String,
        _ chatId: Int,
        _ approval: ApprovalRecord,
        _ buttons: [JSONValue]
    ) async throws -> Int

    nonisolated let interactions: InlineInteractionCoordinator
    nonisolated let dataRoot: URL
    private let token: String
    private let promptSender: PromptSender
    nonisolated let inbox: TelegramInboxDoor

    public init(
        interactions: InlineInteractionCoordinator, dataRoot: URL,
        token: String,
        promptSender: @escaping PromptSender,
        inbox: TelegramInboxDoor
    ) {
        self.interactions = interactions
        self.dataRoot = dataRoot
        self.token = token
        self.promptSender = promptSender
        self.inbox = inbox
    }

    public static let door = "telegram"

    static func buttons(_ row: PartFace.Row, dataRoot: URL) throws -> [JSONValue] {
        guard try ApprovalChatCards.ownerDM(dataRoot: dataRoot) != nil else { return [] }
        return (row.actions ?? []).filter { $0.call != nil && $0.runs(from: door) }.compactMap { action in
            let data = TelegramApprovalCommand.callbackPrefix + action.id
            guard data.utf8.count <= TelegramApprovalCommand.callbackLimit else {
                nativeLog("[telegram-card] %@ on %@ is too long for a Telegram button; not offered there", action.id, row.id)
                return nil
            }
            return .array([.object(["text": .string(NativeAppSecretRedactor.redactText(action.label)), "callback_data": .string(data)])])
        }
    }

    nonisolated func cardRow(_ matter: String) async throws -> PartFace.Row {
        let read: PartFace.Row?
        do { read = try await inbox.row(matter) } catch {
            let words = "The Inbox could not be read (\(error.localizedDescription)); no Telegram card was sent."
            throw NotificationDeliveryFailure(.notDelivered(reason: words), words)
        }
        guard let row = read else {
            let words = "The Inbox has no row for \(matter); no Telegram card was sent."
            throw NotificationDeliveryFailure(.notDelivered(reason: words), words)
        }
        return row
    }

    public func act(_ command: TelegramApprovalCommand, chatId: Int, messageId: Int?, fromUserId: Int?) async -> String {
        let chat = String(chatId)
        let key = Door.telegram(chat: "", thread: nil).key
        func sentHere(_ matter: Experience) -> Bool {
            guard let owed = matter.owes[key], let door = Door(address: owed.to), case .telegram(let destination, _) = door,
                  destination == chat else { return false }
            guard let messageId else { return true }
            return owed.evidence == Experience.Ref(source: door.address, id: String(messageId))
        }
        let found: Experience?
        do {
            let forPerson = ForPerson.at(dataRoot)
            if let id = command.matter { found = try await forPerson.matter(id).flatMap { sentHere($0) ? $0 : nil } }
            else { found = try await forPerson.matters().first(where: sentHere) }
        } catch {
            return "The card's matter could not be read: \(error.localizedDescription) Nothing changed."
        }
        guard let matter = found else {
            return "No card here answers that; nothing changed."
        }
        guard let fromUserId else {
            return TelegramApprovalError.missingUserIdentity.localizedDescription
        }
        do { return try await inbox.act(matter.id, command.action, chat, String(fromUserId)) ?? "Received." }
        catch { return error.localizedDescription }
    }

    func deliverChatCard(id: String, sessionID: String, dataRoot: URL,
                         text: String, chatId: Int, threadId: String?, markup: JSONValue) async throws {
        guard acceptingPassiveDelivery else { throw CancellationError() }
        try Task.checkCancellation()
        let key = "interaction:" + id
        if let delivery = promptDeliveries[key] { return try await delivery.value }
        let delivery = Task {
            try await settle { [self] in
                try await sendInteraction(id: id, sessionID: sessionID, dataRoot: dataRoot,
                    text: text, chatId: chatId, threadId: threadId, markup: markup).get()
            }
        }
        promptDeliveries[key] = delivery
        try await delivery.value
    }

    private func sendInteraction(id: String, sessionID: String, dataRoot: URL,
                                 text: String, chatId: Int, threadId: String?, markup: JSONValue) async -> Result<Void, Error> {
        defer { promptDeliveries["interaction:" + id] = nil }
        do {
            try await recoverInteractionReceipt(id: id, dataRoot: dataRoot)
            guard let matter = try await ApprovalChatCards.interactionMatter(id, dataRoot: dataRoot),
                  matter.owes[Door.telegram(chat: "", thread: nil).key]?.phase != .accepted,
                  let card = try await interactions.interaction(id: id, sessionID: sessionID),
                  card.state.isOpen else { return .success(()) }
            guard acceptingPassiveDelivery else { return .success(()) }
            let topic = threadId.flatMap(Int.init)
            guard threadId == nil || topic != nil else {
                throw NotificationDeliveryFailure(.notDelivered(reason: "The request has an invalid Telegram topic"),
                    "The request has an invalid Telegram topic; no prompt was sent into General.")
            }
            try await deliverOnce(key: "interaction:\(id):\(chatId)", send: {
                let messageID = try await TelegramPollLoop.defaultSendConsentWithReplyMarkupReturningId(
                    self.token, TelegramDestination(chatId: chatId, threadId: topic), text, markup)
                return ["telegram_chat_id": .string(String(chatId)), "telegram_message_id": .string(String(messageID))]
            }, saveReceipt: { fields in
                try await self.saveInteractionReceipt(fields, id: id, dataRoot: dataRoot)
            })
            enqueueSettlement(.interaction(id: id, sessionID: sessionID))
            return .success(())
        } catch { return .failure(error) }
    }

    public func settleChatCard(chatId: Int, messageId: Int, text: String, keyboard: [JSONValue] = []) async throws {
        try await TelegramPollLoop.defaultEditMessageTextWithReplyMarkup(
            token, chatId, messageId, text, .object(["inline_keyboard": .array(keyboard)]))
    }

    public func fileApprovalRequest(
        toolName: String,
        surface: String,
        payload: JSONValue,
        reason: String,
        turn: Turn
    ) async throws -> FiledApproval {
        guard acceptingPassiveDelivery else { throw CancellationError() }
        try Task.checkCancellation()
        let envelope = TurnEnvelope.current(turn: turn, surface: surface)
        let asked = envelope.senderIsNotOwner == true ? try ApprovalChatCards.ownerDM(dataRoot: dataRoot).map(String.init)
            : envelope.verifiedChatId?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let chatIdString = asked, let chatId = Int(chatIdString) else {
            throw TelegramApprovalError.missingChatId
        }
        let sessionId = turn.verifiedSessionID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let metadata = NativeAgentChatApprovalFiler.requestPayload(
            toolName: toolName, surface: surface, payload: payload, turn: turn,
            telegram: .object([
                "chatId": .string(chatIdString),
                "threadId": envelope.senderIsNotOwner == true ? .null : Self.nonEmptyStringValue(envelope.replyRoute.threadId),
                "sessionId": Self.nonEmptyStringValue(sessionId),
            ]))
        let flightID = UUID()
        let task = Task { [turn] in
            let result: Result<String, Error>
            do {
                result = .success(try await createAndPrompt(metadata: metadata,
                                                           reason: reason, chatId: chatId, turn: turn))
            } catch { result = .failure(error) }
            await settle { [self] in await retireFlight(flightID) }
            return try result.get()
        }
        promptFlights[flightID] = task
        let id = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        return .pending(id: id, location: "Telegram")
    }

    private func retireFlight(_ id: UUID) { promptFlights[id] = nil }

    private func createAndPrompt(metadata: JSONValue,
                                 reason: String, chatId: Int, turn: Turn) async throws -> String {
        let record = try await settle { [dataRoot, turn] in
            try await NativeAgentChatApprovalFiler(dataRoot: dataRoot)
                .fileRequest(metadata, reason: reason, turn: turn)
        }
        do {
            try await deliverPrompt(record, chatId: chatId)
        } catch {
            throw AutonomyGateError.notRun(.approvalDeliveryFailed)
        }
        return record.id
    }

    public func promptChatCard(_ approval: ApprovalRecord, chatId: Int) async throws {
        guard acceptingPassiveDelivery else { throw CancellationError() }
        try Task.checkCancellation()
        try await deliverPrompt(approval, chatId: chatId)
    }

    private func deliverPrompt(_ approval: ApprovalRecord, chatId: Int) async throws {
        try Task.checkCancellation()
        let key = "\(approval.id):\(chatId)"
        if let delivery = promptDeliveries[key] { return try await delivery.value }
        let delivery = Task {
            try await settle { [self] in try await sendPrompt(approval, chatId: chatId).get() }
        }
        promptDeliveries[key] = delivery
        try await delivery.value
    }

    private func sendPrompt(_ approval: ApprovalRecord, chatId: Int) async -> Result<Void, Error> {
        defer { promptDeliveries["\(approval.id):\(chatId)"] = nil }
        do {
            let inbox = ApprovalInbox(root: dataRoot)
            let current = try await inbox.get(approval.id)
            let receipt = Self.promptReceipt + String(chatId)
            let owner = try ApprovalChatCards.ownerDM(dataRoot: dataRoot)
            guard current.status == "pending" else { return .success(()) }
            let forPerson = ForPerson.at(dataRoot)
            guard let matter = try await forPerson.matter(approval.id),
                  let owed = matter.owes[Door.telegram(chat: "", thread: nil).key],
                  let door = Door(address: owed.to), case .telegram(let destination, _) = door,
                  destination == String(chatId) else {
                throw NotificationDeliveryFailure(.notDelivered(reason: "The approval has no matching Telegram door"),
                    "The approval has no matching Telegram door; no prompt was sent.")
            }
            if owed.phase == .accepted { return .success(()) }
            guard acceptingPassiveDelivery else { return .success(()) }
            if Self.telegramChatId(current.payload) == String(chatId), case .malformed(let detail) = Self.recordedTopic(current.payload) {
                let words = "The approval's Telegram topic is unreadable (\(detail)); no prompt was sent into General."
                throw NotificationDeliveryFailure(.notDelivered(reason: words), words)
            }
            let buttons = try await Self.buttons(cardRow(approval.id), dataRoot: dataRoot)
            var mark: [String: JSONValue] = [receipt: .bool(true)]
            if chatId == owner {
                mark["telegramPromptedAt"] = .string(NativeTimestampFormat.plainZulu(Date()))
                if !approval.requiresExecutableReview { mark["telegramChatId"] = .string(String(chatId)) }
            }
            let receiptFields = mark
            try await deliverOnce(key: "approval:\(approval.id):\(chatId)", send: {
                let message = try await self.promptSender(self.token, chatId, approval, buttons)
                return receiptFields.merging(["messageId": .string(String(message))]) { _, new in new }
            }, saveReceipt: { fields in
                try await self.saveApprovalReceipt(fields, id: approval.id, door: door)
            })
            return .success(())
        } catch { return .failure(error) }
    }

    enum RecordedTopic: Equatable {
        case absent
        case topic(Int)
        case malformed(String)
    }

    private static func promptOrigin(_ payload: JSONValue) -> [String: JSONValue]? {
        guard let fields = payload.objectValue else { return nil }
        guard fields["kind"] == .string("agent_acp_live_approval") else { return fields["telegram"]?.objectValue }
        guard let origin = fields["origin"]?.objectValue, origin["surface"] == .string("telegram") else { return nil }
        return origin
    }

    static func recordedTopic(_ payload: JSONValue) -> RecordedTopic {
        guard let telegram = promptOrigin(payload) else { return .absent }
        switch telegram["threadId"] {
        case .none, .null?: return .absent
        case .int(let value)?:
            if let topic = Int(exactly: value) { return .topic(topic) }
            return .malformed("integer outside Int")
        case .double(let value)?:
            if value.isFinite, value.rounded(.towardZero) == value, let topic = Int(exactly: value) {
                return .topic(topic)
            }
            return .malformed("non-integral or out-of-range number")
        case .string(let value)?:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return .absent }
            if let topic = Int(trimmed) { return .topic(topic) }
            return .malformed("non-numeric string")
        case .bool?, .array?, .object?: return .malformed("wrong JSON type")
        }
    }

    private static func telegramThreadId(_ payload: JSONValue) -> Int? {
        if case .topic(let topic) = recordedTopic(payload) { return topic }
        return nil
    }

    private static func telegramChatId(_ payload: JSONValue) -> String? {
        guard let telegram = promptOrigin(payload) else { return nil }
        let key = payload.objectValue?["kind"] == .string("agent_acp_live_approval") ? "destinationId" : "chatId"
        switch telegram[key] {
        case .string(let value)?: return value
        case .int(let value)?: return String(value)
        case .double(let value)?: return Int(exactly: value.rounded(.towardZero)).map { String($0) }
        default: return nil
        }
    }

    static func approvalPromptText(approval: ApprovalRecord, dataRoot: URL) -> String {
        func redacted(_ text: String) -> String {
            TurnSecretRedactor.redactText(NativeAppSecretRedactor.redactText(text)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let matter = approval.matter(dataRoot: dataRoot)
        let why = redacted(matter.summary), says = redacted(matter.words)
        let card = [redacted(matter.title), why, says == why ? "" : says].filter { !$0.isEmpty }.joined(separator: "\n\n")
        return card + "\n\nYou can also reply with /approve \(approval.id) or /deny \(approval.id)."
    }

    public static func sendTelegramApprovalPrompt(
        token: String,
        chatId: Int,
        approval: ApprovalRecord,
        buttons: [JSONValue],
        dataRoot: URL,
        send: @Sendable (String, TelegramDestination, String, JSONValue) async throws -> Int
    ) async throws -> Int {
        if approval.requiresExecutableReview {
            return try await send(token, TelegramDestination(chatId: chatId, threadId: nil),
                           """
                               \(TurnSecretRedactor.redactText(NativeAppSecretRedactor.redactText(approval.title))) Review and approve it on the Mac \
                               or phone, where the whole script shows.
                               """,
                           .object(["inline_keyboard": .array([])]))
        }
        let text = approvalPromptText(approval: approval, dataRoot: dataRoot)
        let replyMarkup: JSONValue = .object(["inline_keyboard": .array(buttons)])
        return try await send(
            token,
            TelegramDestination(
                chatId: chatId,
                threadId: telegramChatId(approval.payload) == String(chatId)
                    ? Self.telegramThreadId(approval.payload) : nil
            ),
            text,
            replyMarkup
        )
    }

    private static func nonEmptyStringValue(_ raw: String?) -> JSONValue {
        raw.trimmedNonEmpty.map(JSONValue.string) ?? .null
    }

}

private enum TelegramApprovalError: LocalizedError {
    case missingChatId
    case missingUserIdentity

    var errorDescription: String? {
        switch self {
        case .missingChatId:
            return "Telegram approval could not determine the verified chat id."
        case .missingUserIdentity:
            return "Telegram approval could not determine the verified user identity."
        }
    }
}
