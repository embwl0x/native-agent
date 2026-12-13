import SenseCore
import NativeAgentCore
import Foundation
import MacNerves
import NativeAgentShared
import PersistenceCore
import MindCore

// Blueprint: | `MacPhoneRequestChannel.swift` | Authenticated phone-request results; a late answer to an issued request returns once with its photo kept. |

@MainActor
public final class MacPhoneRequestChannel {
    private weak var bridge: iCloudBridge?
    private final class Pending {
        let done = ScopedWaiter()
        var result: Result<BridgeMessage, Error>?
    }
    private var pending: [String: Pending] = [:]
    private var sendTask: Task<Void, Never>?
    private var sendFinished: ScopedWaiter?

    init(bridge: iCloudBridge) { self.bridge = bridge }

    func isWaiting(for requestID: String) -> Bool { pending[requestID] != nil }

    public func request(_ request: PhoneRequest, deadline: ContinuousClock.Instant?) async throws -> BridgeMessage {
        guard let bridge else { throw DeviceSyncError.notConfigured }
        if let blocker = bridge.phoneRequestBlocker {
            throw ToolFailureError(blocker, effects: .none, code: "phone_reachability_unconfirmed", status: .refused)
        }
        guard bridge.usesCloudKitDeviceTransport else { throw DeviceSyncError.notConfigured }
        guard pending.isEmpty else {
            throw DeviceSyncError.underlying(message: "Another phone request is waiting. Let it finish first.")
        }
        if let finished = sendFinished {
            await finished.park(budget: .init(deadline: deadline))
        }
        try Task.checkCancellation()
        guard pending.isEmpty, sendTask == nil else {
            throw DeviceSyncError.underlying(
                message: """
                    The preceding phone request is still settling. Its send was not cancelled. Read the setting \
                    before another change.
                    """)
        }
        try Task.checkCancellation()
        let text = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        let response = Pending()
        pending[request.id] = response
        let finished = ScopedWaiter()
        sendFinished = finished
        sendTask = Task { [weak self] in
            defer { self?.sendTask = nil; self?.sendFinished = nil; finished.resume() }
            do {
                let integration = MacIntegrationID.notifyMobile
                let name = MacIntegrationID.displayName(for: integration)
                let tap = "Trust > Mac > Apps and features > \(name) > Write"
                guard try await MacIntegrationPermissionStore(dataRoot: bridge.sync.dataRoot).allows(integration, mode: .write) else {
                    throw ToolFailureError("operator_permission_off: \(name) Write is off. Only the owner can enable \(tap).",
                        effects: .none, owner: "security/mac_integration_permissions.json \(integration).write",
                        tap: tap, personDecides: true, code: "operator_permission_off", status: .refused,
                        instruction: "Only the owner can enable this switch.")
                }
                guard self?.pending[request.id] != nil else { return }
                _ = try await bridge.sendChatMessage(text: text,
                    metadata: ["kind": PhoneRequest.messageKind], messageID: request.id)
            } catch { self?.finish(request.id, result: .failure(error)) }
        }
        await response.done.park(budget: .init(deadline: deadline))
        if pending[request.id] === response {
            finish(request.id, result: .failure(CancellationError()))
        }
        guard let result = response.result else {
            throw DeviceSyncError.underlying(message: "Phone request waiting ended without a result; its outcome is unconfirmed.")
        }
        return try result.get()
    }

    func receive(_ message: BridgeMessage) async throws {
        let result = try JSONDecoder().decode(PhoneRequestResult.self, from: Data(message.text.utf8))
        guard result.requestID == message.correlationID else {
            throw DeviceSyncError.underlying(message: "The phone request result does not match its signed correlation ID.")
        }
        guard pending[result.requestID] == nil else {
            finish(result.requestID, result: .success(message))
            return
        }
        guard let bridge else { throw DeviceSyncError.notConfigured }
        let root = bridge.sync.dataRoot
        guard let issued = try await Self.issued(result.requestID, dataRoot: root) else {
            let values = result.values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
            try await Attention.postChecked(Happening(.world, subject: "phone:request:" + result.requestID, door: "phone",
                words: "The phone answered request \(result.requestID) after the wait ended: \(result.status.rawValue)"
                    + (values.isEmpty ? "" : " (\(values))") + (result.message.map { ". \($0)" } ?? "") + ".",
                once: "phone:request:" + result.requestID), dataRoot: root)
            return
        }
        let id = issued.id
        var words = "Your phone request \(id) (\(issued.kind.rawValue)) was answered after its wait ended: \(result.status.rawValue)."
        if result.status == .completed, issued.kind == .pickPhoto || issued.kind == .capturePhoto {
            if let data = Self.validPhoto(message) {
                let path = try await VolumeIO.run { try Self.keepPhoto(data, requestID: id, dataRoot: root) }
                words += " Photo: " + path
            } else {
                words += " Its photo attachment was not valid, so no photo was kept."
            }
        }
        let steered = issued.steer.map { !$0.sources.isEmpty || !$0.elevated.isEmpty } ?? true
        try await Attention.postChecked(Happening(.returned, subject: "phone:request:" + id, door: "phone", words: words,
            once: "phone:request:" + id, peers: issued.steer?.sources, elevated: issued.steer?.elevated, settled: steered),
            dataRoot: root)
    }

    nonisolated static let issuedKind = "phone.request.issued"

    nonisolated static func recordIssued(_ request: PhoneRequest, turn: Turn, dataRoot: URL) async throws {
        let carried = PeerDataTaint.carried(turn: turn)
        let sources = Set(carried.sources + turn.steeringStamp()).sorted()
        let event = TurnTraceEvent(turnId: turn.id, kind: issuedKind, sessionId: turn.session, payload: .object([
            "request_id": .string(request.id), "request_kind": .string(request.kind.rawValue),
            "steer": .object(["sources": .array(sources.map(JSONValue.string)),
                              "elevated": .array(carried.elevated.map(JSONValue.string))]),
        ]), turn: turn)
        guard try await TurnTracePersistLane(dataRootOverride: dataRoot).appendChecked(event, durable: true) else {
            throw DeviceSyncError.underlying(message: "The phone request's dispatch record was not saved, so the request was not sent.")
        }
    }

    nonisolated static func issued(_ requestID: String, dataRoot: URL) async throws
        -> (id: String, kind: PhoneRequest.Kind, steer: (sources: [String], elevated: [String])?)? {
        var query = ExperienceStore.DetailQuery(kinds: [issuedKind], limit: 1, newestFirst: true)
        query.holding = ["$.payload.request_id": String(decoding: try JSONEncoder().encode(requestID), as: UTF8.self)]
        let read = try await TurnTracePersistLane(dataRootOverride: dataRoot).events(query)
        guard let fields = read.events.first?.payload.objectValue else {
            if read.unreadable > 0 {
                throw DeviceSyncError.underlying(message: "The phone request's dispatch record could not be read; the answer stays queued.")
            }
            return nil
        }
        guard let id = fields["request_id"]?.stringValue, UUID(uuidString: id) != nil,
              let kind = fields["request_kind"]?.stringValue.flatMap(PhoneRequest.Kind.init(rawValue:)) else { return nil }
        return (id, kind, try? PeerDataTaint.steer(in: fields["steer"]))
    }

    nonisolated static func validPhoto(_ message: BridgeMessage) -> Data? {
        guard let photo = message.attachments?.first, message.attachments?.count == 1,
              photo.type == "image", photo.mime == "image/jpeg",
              let data = Data(base64Encoded: photo.base64), data.count == photo.byteSize, data.count <= 450_000 else { return nil }
        return data
    }

    nonisolated static func keepPhoto(_ data: Data, requestID: String, dataRoot: URL) throws -> String {
        let folder = dataRoot.appendingPathComponent("generated/phone", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("\(requestID).jpg")
        try data.write(to: path, options: .atomic)
        return path.path
    }

    func stop() {
        for id in Array(pending.keys) {
            finish(id, result: .failure(DeviceSyncError.underlying(
                message: "Phone sync stopped before this request settled; delivery and the phone's outcome are unknown."
            )))
        }
        sendTask?.cancel()
    }

    private func finish(_ id: String, result: Result<BridgeMessage, Error>) {
        guard let value = pending.removeValue(forKey: id) else { return }
        value.result = result
        value.done.resume()
    }
}
