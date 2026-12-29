import Foundation
import MindCore
import MacNerves
import DeskCore
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `MacIntegrationDeliveryActions.swift` | Rooted integration execution with native evidence and shared notification delivery |

public struct MacIntegrationDeliveryActions: ChatMacIntegrationToolBridge {
    private struct Operation: Sendable {
        let turn: Turn
        let context: MacOperationContext
    }
    private var operation: Operation?
    private var dataRoot: URL { deviceSync().dataRoot }
    private let connectorActions: @Sendable () -> ConnectorActions
    private let router: @Sendable () -> AttentionRouter
    private let deviceSync: @Sendable () -> DeviceSync

    public init(connectorActions: @escaping @Sendable () -> ConnectorActions,
                router: @escaping @Sendable () -> AttentionRouter, deviceSync: @escaping @Sendable () -> DeviceSync) {
        self.connectorActions = connectorActions
        self.router = router
        self.deviceSync = deviceSync
    }

    public func serving(turn: Turn, context: MacOperationContext) -> any MacIntegrationToolBridge {
        var bridge = self
        bridge.operation = Operation(turn: turn, context: context)
        return bridge
    }

    private func held() throws -> Operation {
        guard let operation else {
            throw ToolFailureError("The Mac integration has no originating operation. Nothing ran.", effects: .none)
        }
        return operation
    }

    public func argumentRefusal(tool: String, input: [String: JSONValue], turn: Turn) async -> JSONValue? {
        await LocalPIMConnectorActions.argumentRefusal(tool: tool, input: input)
    }

    public func calendarListUpcoming(input: [String: JSONValue]) async throws -> JSONValue {
        let operation = try held()
        return try await LocalPIMConnectorActions.calendarListUpcoming(input: input, handsBack: operation.context.handsBack,
            includesNextEntry: operation.turn.envelope?.workIdentity == NativeAgentEngine.calendarWatchWork, reach: operation.turn.reach)
    }

    public func calendarCalendars(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.calendarCalendars(input: input, handsBack: held().context.handsBack)
    }

    public func calendarFreeBusy(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.calendarFreeBusy(input: input, handsBack: held().context.handsBack)
    }

    public func remindersQuery(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersQuery(input: input, handsBack: held().context.handsBack, reach: held().turn.reach)
    }

    public func remindersRead(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersRead(input: input, handsBack: held().context.handsBack)
    }

    public func remindersLists(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersLists(input: input, handsBack: held().context.handsBack)
    }

    public func remindersUpdate(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersUpdate(input: input, handsBack: held().context.handsBack, turn: held().turn)
    }

    public func remindersListDueToday(input: [String: JSONValue], dataRoot: URL) async throws -> JSONValue {
        let operation = try held()
        return try await MacAssistantParts.dueReminders(input: input, dataRoot: dataRoot, turn: operation.turn, context: operation.context)
    }

    public func macNotify(input: [String: JSONValue]) async throws -> JSONValue {
        try await connectorActions().runMacNotify(input: input, toolName: "mac_notify", turn: held().turn)
    }

    public func mobileNotify(input: [String: JSONValue], surface: String) async throws -> JSONValue {
        let router = router()
        return try await AppToolExecutor.mobileNotify(input: input, surface: surface, toolName: "mobile_notify", turn: held().turn) { note, userInfo,
            turn in
            try await AppToolExecutor.defaultMobileNotificationSender(note, userInfo: userInfo, router: router, turn: turn)
        }
    }

    public func phoneRequest(input: [String: JSONValue], sink: LocalToolImage.Sink?) async throws -> JSONValue {
        let operation = try held()
        return try await Self.phoneRequest(input: input, sink: sink, deviceSync: deviceSync(), turn: operation.turn, context: operation.context)
    }

    public func contactsSearch(input: [String: JSONValue]) async throws -> JSONValue {
        try await MacContactsExecutor.search(input: input, context: held().context, reach: held().turn.reach)
    }

    public func contactsCreateOrUpdate(input: [String: JSONValue]) async throws -> JSONValue {
        try await MacContactsExecutor.createOrUpdate(input: input, context: held().context)
    }

    public func calendarCreateEvent(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.calendarCreateEvent(input: input, handsBack: held().context.handsBack, turn: held().turn)
    }

    public func calendarModifyEvent(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.calendarModifyEvent(input: input, handsBack: held().context.handsBack, turn: held().turn)
    }

    public func calendarDeleteEvent(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.calendarDeleteEvent(input: input, handsBack: held().context.handsBack, turn: held().turn)
    }

    public func remindersCreate(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersCreate(input: input, handsBack: held().context.handsBack, turn: held().turn)
    }

    public func remindersListRename(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersListRename(input: input, handsBack: held().context.handsBack)
    }

    public func remindersListCreate(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersListCreate(input: input, handsBack: held().context.handsBack)
    }

    public func remindersComplete(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersComplete(input: input, handsBack: held().context.handsBack, turn: held().turn)
    }
    public func remindersDelete(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersDelete(input: input, handsBack: held().context.handsBack, turn: held().turn)
    }





    public func contactsDelete(input: [String: JSONValue]) async throws -> JSONValue {
        try await MacContactsExecutor.delete(input: input, context: held().context)
    }


    public func schedulerListJobs(input: [String: JSONValue]) async throws -> JSONValue {
        try await ScheduledReads.list(dataRoot: dataRoot)
    }

    public func schedulerCreateJob(input: [String: JSONValue]) async throws -> JSONValue {
        try await ScheduledReads.create(input.filter { !["__session_id", "session_id"].contains($0.key) },
            dataRoot: dataRoot, parts: NativeAgentEngine.forRoot(dataRoot).partBinding)
    }

    public func schedulerCancelJob(input: [String: JSONValue]) async throws -> JSONValue {
        try await ScheduledReads.cancel(schedulerJobID(input), dataRoot: dataRoot)
    }

    private func schedulerJobID(_ input: [String: JSONValue]) -> String {
        (input["job_id"]?.stringValue ?? input["jobId"]?.stringValue ?? input["id"]?.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func spotlightSearch(input rawInput: [String: JSONValue]) async throws -> JSONValue {
        var input = rawInput
        if let name = input["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            input["query"] = .string("kMDItemFSName == \"*\(name.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "*", with: ""))*\"cd")
            input["name"] = nil; input["q"] = nil
        }
        return try await connectorActions().runMacSpotlightSearch(input: input, toolName: "mac_spotlight_search", turn: held().turn)
    }


    public static func phoneRequest(input: [String: JSONValue], sink: LocalToolImage.Sink?, deviceSync: DeviceSync, turn: Turn,
                                    context: MacOperationContext) async throws -> JSONValue {
        let kindName = input["kind"]?.stringValue
        if kindName == "withdraw" {
            guard let id = input["request_id"]?.stringValue.trimmedNonEmpty, UUID(uuidString: id) != nil else {
                throw DeviceSyncError.underlying(message: "Taking an ask back needs the request_id it returned.")
            }
            try await deviceSync.bridge.phoneRequests.withdraw(id, deadline: context.deadline)
            return try PhoneAnswer(requestId: id,
                message: "The phone takes it down when it hears this. An answer already on its way still comes back to me.").answer(status: "withdrawn")
        }
        guard let kind = kindName.flatMap(PhoneRequest.Kind.init(rawValue:)), kind.isAsk else {
            throw DeviceSyncError.underlying(message: "kind must be location.current, photo.pick, photo.capture, or withdraw.")
        }
        if let params = input["params"], params != .null, params != .object([:]) {
            throw DeviceSyncError.underlying(message: "These phone requests take empty params.")
        }
        let given = input["wait_seconds"] ?? .null, asked = AskedWait(given, least: 1, longest: 120)
        guard asked != nil || given == .null else { throw DeviceSyncError.underlying(message: "wait_seconds must be 1–120.") }
        let stay = asked?.seconds ?? 60
        guard try PairedPhoneStore.pairedCountChecked(at: deviceSync.dataRoot.appendingPathComponent("paired_phones.json")) > 0 else {
            throw DeviceSyncError.underlying(message: "No paired phone. Pair an iPhone in NativeAgent before asking it for location or a photo.")
        }
        let request = PhoneRequest(ask: kind, why: (input["why"]?.stringValue.trimmedNonEmpty).map { String($0.prefix(200)) })
        let bridge = await deviceSync.bridge
        let held = try await bridge.phoneRequests.ask(request, turn: turn, stay: .seconds(stay), deadline: context.deadline)
        guard let result = held.reply else {
            let waiting = try PhoneAnswer(requestId: request.id, message: """
                The ask stands on the phone until the user answers it or I take it back with kind withdraw. The answer returns to this \
                conversation on its own; do not ask again.
                """, alert: held.alert).answer(status: "waiting")
            return asked?.telling(waiting) ?? waiting
        }
        var told = PhoneAnswer(requestId: result.requestID, values: result.values, message: result.message)
        if result.status == .completed, kind == .pickPhoto || kind == .capturePhoto {
            let root = deviceSync.dataRoot
            guard let bytes = try ZoneHand.photo(request.id, root: root) else {
                throw DeviceSyncError.underlying(message: "The phone result had no valid photo attachment.")
            }
            let path = ZoneHand.photoURL(request.id, root).path
            let shown: (Bool, String)
            do {
                if try TrustCenter(dataRoot: root).loadMultimodalPolicyChecked().vision_api_calls {
                    let given = LocalToolImage.deliver(bytes, name: "phone-photo.jpg", sink: sink).objectValue ?? [:]
                    let seen = given["image_pixels"]?.boolValue == true
                    shown = (seen, seen ? "Shown below." : given["error"]?.stringValue ?? "Image unseen.")
                } else { shown = (false, "Image understanding is off.") }
            } catch { shown = (false, error.localizedDescription) }
            told.pictures = [PictureFile(path: path, mime: "image/jpeg", byteSize: bytes.count, shown: shown)]
        }
        return try told.answer(status: result.status.rawValue)
    }

}

public struct MacNotificationPosting: NotificationPosting {
    private let turn: Turn?

    public init(turn: Turn?) {
        self.turn = turn
    }
    public func postNotificationReceipt(
        title: String,
        message: String,
        soundName: String?
    ) async throws -> NotificationPostReceipt {
        let result = await NativeAgentNotifications.postMessage(
            title: title, body: message, soundName: soundName, router: NativeAgentEngine.live.ports.backgroundWork.attention,
            turn: turn)
        let outcome = result.notificationOutcome
        let authorization: NotificationAuthorizationDisposition?
        switch outcome {
        case .delivered:
            authorization = result.authorizationStatus == "provisional" ? .provisional : .authorized
        case .deferred, .waiting, .unknown:
            authorization = nil
        case .notDelivered, .suppressed:
            throw MacControlError.notificationFailed(result.error ?? result.delivery)
        }
        return NotificationPostReceipt(
            authorization: authorization, requestIdentifier: result.identifier, delivery: outcome
        )
    }
}
