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
            includesNextEntry: operation.turn.envelope?.workIdentity == NativeAgentEngine.calendarWatchWork)
    }

    public func calendarCalendars(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.calendarCalendars(input: input, handsBack: held().context.handsBack)
    }

    public func calendarFreeBusy(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.calendarFreeBusy(input: input, handsBack: held().context.handsBack)
    }

    public func remindersQuery(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersQuery(input: input, handsBack: held().context.handsBack)
    }

    public func remindersRead(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersRead(input: input, handsBack: held().context.handsBack)
    }

    public func remindersLists(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersLists(input: input, handsBack: held().context.handsBack)
    }

    public func remindersUpdate(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersUpdate(input: input, handsBack: held().context.handsBack)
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

    public func phoneRequest(input: [String: JSONValue]) async throws -> JSONValue {
        let operation = try held()
        return try await Self.phoneRequest(input: input, deviceSync: deviceSync(), turn: operation.turn, context: operation.context)
    }

    public func contactsSearch(input: [String: JSONValue]) async throws -> JSONValue {
        try await MacContactsExecutor.search(input: input, context: held().context)
    }

    public func contactsCreateOrUpdate(input: [String: JSONValue]) async throws -> JSONValue {
        try await MacContactsExecutor.createOrUpdate(input: input, context: held().context)
    }

    public func calendarCreateEvent(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.calendarCreateEvent(input: input, handsBack: held().context.handsBack)
    }

    public func calendarModifyEvent(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.calendarModifyEvent(input: input, handsBack: held().context.handsBack)
    }

    public func calendarDeleteEvent(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.calendarDeleteEvent(input: input, handsBack: held().context.handsBack)
    }

    public func remindersCreate(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersCreate(input: input, handsBack: held().context.handsBack)
    }

    public func remindersListRename(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersListRename(input: input, handsBack: held().context.handsBack)
    }

    public func remindersListCreate(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersListCreate(input: input, handsBack: held().context.handsBack)
    }

    public func remindersComplete(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersComplete(input: input, handsBack: held().context.handsBack)
    }
    public func remindersDelete(input: [String: JSONValue]) async throws -> JSONValue {
        try await LocalPIMConnectorActions.remindersDelete(input: input, handsBack: held().context.handsBack)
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


    public static func phoneRequest(input: [String: JSONValue], deviceSync: DeviceSync, turn: Turn,
                                    context: MacOperationContext) async throws -> JSONValue {
        guard let kindName = input["kind"]?.stringValue, let kind = PhoneRequest.Kind(rawValue: kindName), !kind.isSettings else {
            throw DeviceSyncError.underlying(message: "kind must be location.current, photo.pick, or photo.capture.")
        }
        if let params = input["params"], params != .null, params != .object([:]) {
            throw DeviceSyncError.underlying(message: "These phone requests take empty params.")
        }
        let wait: Int
        if let value = input["wait_seconds"], value != .null {
            guard case .int(let seconds) = value, (1...120).contains(seconds) else {
                throw DeviceSyncError.underlying(message: "wait_seconds must be 1–120.")
            }
            wait = Int(seconds)
        } else { wait = 60 }
        guard try PairedPhoneStore.pairedCountChecked(at: deviceSync.dataRoot.appendingPathComponent("paired_phones.json")) > 0 else {
            throw DeviceSyncError.underlying(message: "No paired phone. Pair an iPhone in NativeAgent before asking it for location or a photo.")
        }
        let request = PhoneRequest(kind: kind, waitSeconds: wait)
        try await MacPhoneRequestChannel.recordIssued(request, turn: turn, dataRoot: deviceSync.dataRoot)
        let bridge = await deviceSync.bridge
        let reply = try await bridge.phoneRequests.request(request, deadline: context.deadline)
        let result = try JSONDecoder().decode(PhoneRequestResult.self, from: Data(reply.text.utf8))
        var output: [String: JSONValue] = [
            "request_id": .string(result.requestID), "status": .string(result.status.rawValue),
            "values": .object(result.values.mapValues { .string($0) })
        ]
        if let message = result.message { output["message"] = .string(message) }
        if result.status == .completed, kind == .pickPhoto || kind == .capturePhoto {
            guard let data = MacPhoneRequestChannel.validPhoto(reply) else {
                throw DeviceSyncError.underlying(message: "The phone result had no valid photo attachment.")
            }
            let path = try MacPhoneRequestChannel.keepPhoto(data, requestID: request.id, dataRoot: deviceSync.dataRoot)
            let vision = LocalToolImage.showProducedImage(at: URL(fileURLWithPath: path), name: "phone-photo.jpg", sink: nil)
            output["attachments"] = .array([.object([
                "type": .string("image"), "mime": .string("image/jpeg"), "path": .string(path),
                "byteSize": .int(Int64(data.count)), "shownToModel": .bool(vision.shown), "visionNote": .string(vision.note)
            ])])
        }
        return .object(output)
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
        case .deferred, .unknown:
            authorization = nil
        case .notDelivered, .suppressed:
            throw MacControlError.notificationFailed(result.error ?? result.delivery)
        }
        return NotificationPostReceipt(
            authorization: authorization, requestIdentifier: result.identifier, delivery: outcome
        )
    }
}
