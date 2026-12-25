import Foundation
import CryptoKit
import AppKit
import Combine
import NativeAgentShared
import PersistenceCore
import SenseCore
import NativeAgentCore
import MacNerves
import ProviderRouting
import OSLog
import Network
// Blueprint: | `iCloudBridge+Receiving.swift` | What a phone's letter does here, how a taken message is delivered to its turn, the beat that settles what is still owed, and what each read of the conversation says about the link |

extension iCloudBridge {
    public func observeIncomingMessages(onMessage: @escaping (BridgeMessage, ICloudPhoneRoute) async -> Bool) {
        messageHandler = onMessage
        Task { await answerWhatIsHeld() }
    }
    func receive(_ message: BridgeMessage) async -> Bool {
        let handled = await handle(message)
        if !handled { nativeLog("[iCloudBridge] holding phone letter %@ for the next read: %@", message.id, syncStatus) }
        return handled
    }
    private func handle(_ msg: BridgeMessage) async -> Bool {
        guard msg.sender == "ios" else {
            syncStatus = "Rejected iPhone message (CloudKit): sender_invalid"
            return true
        }
        let generation = setupGeneration
        let rejection: String?
        do { rejection = try await incomingVerifier.rejection(msg) }
        catch {
            syncStatus = "iPhone pairing unavailable — repair the Mac pairing key"
            nativeLog("[iCloudBridge] deferring phone letter %@: %@", msg.id, error.localizedDescription)
            return false
        }
        guard isSetUp, generation == setupGeneration else { return false }
        if let reason = rejection {
            if reason == "stale_timestamp" {
                guard await sendIncomingRejection(msg, reason: Date() > msg.timestamp ? "request_expired" : "clock_ahead",
                                                  routeKey: nil) else { return false }
            }
            nativeLog("[iCloudBridge] dropping phone letter %@: %@", msg.id, reason)
            syncStatus = "Rejected iPhone message (CloudKit): \(reason)"
            return true
        }
        guard await recordPhoneContact(eventID: msg.id, channel: .chat, peerCreatedAt: msg.timestamp, isCurrent: { [self] in
            isSetUp && generation == setupGeneration
        }) else { return false }
        if msg.metadata?["kind"] == PhonePlaceEvent.messageKind {
            guard let event = try? JSONDecoder().decode(PhonePlaceEvent.self, from: Data(msg.text.utf8)),
                  event.id == msg.id, event.isValid else {
                nativeLog("[iCloudBridge] dropping iOS→Mac CK msg %@: %@", msg.id, "invalid_place_event")
                return true
            }
            do {
                let root = sync.dataRoot
                try await sync.storage.perform {
                    let previous = try PhonePlaceHistory.read(root).filter { $0.placeID == event.placeID }
                        .max { $0.timestamp < $1.timestamp }
                    try PhonePlaceHistory.record(event, dataRoot: root)
                    if let previous {
                        guard event.timestamp > previous.timestamp,
                              (event.transition == .left) != (previous.transition == .left) else { return }
                    }
                    let fresh = (0...PhoneSenseHistory.freshFor).contains(Date().timeIntervalSince(event.timestamp))
                    Attention.post(Happening(.world, subject: "phone:place:" + event.placeID, door: "phone",
                        words: "Phone: \(event.transition.rawValue) \(String(reflecting: event.name))."
                            + (fresh ? "" : " Reading at \(event.timestamp.formatted(.iso8601)); current unknown."),
                        once: "phone:place:" + event.placeID + ":" + event.transition.rawValue + ":"
                            + String(event.timestamp.timeIntervalSince1970)),
                        dataRoot: root)
                }
                return true
            } catch {
                syncStatus = "iPhone place event could not be saved: \(error.localizedDescription)"
                return false
            }
        }
        if let words = KnownWord.words(in: msg) {
            do { try await sync.phoneKnows(words) }
            catch {
                syncStatus = "What the phone opened could not be saved: \(error.localizedDescription)"
                return false
            }
            return true
        }
        if msg.metadata?["kind"] == PhoneRequestResult.messageKind {
            do { try await sync.zone.receiveAnswer(msg) }
            catch {
                syncStatus = "The phone request result could not be read: \(error.localizedDescription)"
                return false
            }
            return true
        }
        if msg.metadata?["kind"] == "icloud_action" {
            let handled = await sync.engine.processCloudKitActionMessage(msg)
            if handled {
                lastSyncAt = Date()
                syncStatus = "Processed iPhone action (CloudKit)"
            }
            return handled
        }
        nativeLog("[iCloudBridge] dropping phone letter %@: no known kind", msg.id)
        return true
    }
    private func sendIncomingRejection(_ message: BridgeMessage, reason: String, routeKey: String?) async -> Bool {
        let text: String
        switch reason {
        case "request_expired":
            text = "Your Mac received this after its request window expired. It wasn't started."
        case "clock_ahead":
            text = "iPhone message rejected: its timestamp is in the future. Check both devices' clocks and try again."
        case "message_id_collision":
            text = "This message ID already belongs to a different request. This request wasn't started."
        default:
            text = "Couldn't finish the reply."
        }
        do {
            let isOutcomeError = reason == "unknown_outcome" || reason == "message_id_collision"
            var metadata = ["kind": isOutcomeError ? "error" : "rejection", "reason": reason, "errorDetail": text]
            if let routeKey { metadata["targetSourceKey"] = routeKey }
            _ = try await sendChatMessage(text: text, sessionID: message.sessionID, correlationID: message.id, metadata: metadata)
            return true
        } catch {
            syncStatus = "iPhone response could not be sent — retaining request for retry"
            return false
        }
    }
    private func refuseMalformedChat(_ message: BridgeMessage, _ malformed: ICloudPhoneRoute.Malformed,
                                     dataRoot: URL) async -> IncomingChatDelivery {
        nativeLog("[iCloudBridge] refusing iOS chat %@: malformed %@", message.id, malformed.field)
        guard let routeKey = malformed.routeKey else {
            syncStatus = malformed.words + " Update the iPhone app, then send it again."
            Attention.post(Happening(.world, subject: "phone:chat", door: "phone",
                words: malformed.words + " It was not run and nothing was sent back. The user needs to update the iPhone app and send it again.",
                once: "phone:chat:" + message.id), dataRoot: dataRoot)
            return .rejected
        }
        do {
            _ = try await sendChatMessage(text: malformed.words, sessionID: message.sessionID, correlationID: message.id,
                metadata: ["kind": "error", "reason": "malformed_request", "errorDetail": malformed.words,
                           "targetSourceKey": routeKey])
            return .rejected
        } catch {
            syncStatus = "iPhone response could not be sent — retaining request for retry"
            return .deferred
        }
    }
    enum IncomingChatDelivery { case delivered, handled, rejected, deferred }
    func deliverIncomingChat(_ message: BridgeMessage, expires: Bool = true) async -> IncomingChatDelivery {
        guard isSetUp, !inFlightIncomingMessageIDs.contains(message.id) else { return .deferred }
        let generation = setupGeneration
        inFlightIncomingMessageIDs.insert(message.id)
        defer {
            inFlightIncomingMessageIDs.remove(message.id)
        }
        let dataRoot = sync.dataRoot
        let route: ICloudPhoneRoute
        do throws(ICloudPhoneRoute.Malformed) { route = try ICloudPhoneRoute.read(message.metadata) }
        catch { return await refuseMalformedChat(message, error, dataRoot: dataRoot) }
        let reservation = await Self.reserveChat(message, dataRoot: dataRoot, canDispatch: messageHandler != nil, expires: expires)
        guard isSetUp, generation == setupGeneration else { return .deferred }
        switch reservation {
        case .reserved, .joined, .cancelled, .interrupted, .stale:
            do {
                let retained = try await sync.storage.perform {
                    if try Self.retainedPhoneEnding(message.id, route: route, dataRoot: dataRoot) != nil { return true }
                    guard let noPost = try Self.retainedReplyPublication(id: Self.noPostPublicationID(message.id),
                        correlationID: message.id, dataRoot: dataRoot) else { return false }
                    guard Self.isNoPostPublication(noPost.metadata), noPost.metadata?["targetSourceKey"] == route.routeKey else {
                        throw DeviceSyncError.conflict
                    }
                    return true
                }
                if retained {
                    return await Self.finishChat(message, dataRoot: dataRoot) ? .handled : .deferred
                }
            } catch { return .deferred }
        default:
            break
        }
        switch reservation {
        case .cancelled:
            do {
                let record = try await sync.storage.perform { try Self.readChat(message.id, dataRoot: dataRoot) }
                let session = record.assistantSessionId ?? message.sessionID
                do {
                    if let session, let answer = try await TurnRunner.savedReply(
                        dataRoot: dataRoot, sessionId: session, runId: message.id) {
                        guard try await recoverReply(answer, route: AgentBridgeCompletionRoute(surface: "ios",
                            sessionId: session, sourceKey: route.routeKey, replyTo: route.replyTo,
                            correlationId: message.id)) != .owed else { return .deferred }
                        return await Self.finishChat(message, dataRoot: dataRoot) ? .handled : .deferred
                    }
                } catch MacChatTurnTranscriptProofReaderError.invalidEvidence {
                    nativeLog("[iCloudBridge] saved terminal evidence is invalid during Stop for run %@", message.id)
                }
                if let session, try await sync.storage.perform({ try TurnRunner.hasReplyCheckpoint(
                    dataRoot: dataRoot, sessionId: session, runId: message.id) }) {
                    return .deferred
                }
                guard await sendTerminalWithoutSavedReply("Stopped.", kind: "cancelled", to: message,
                    sessionID: session, route: route) else { return .deferred }
                return await Self.finishChat(message, dataRoot: dataRoot) ? .handled : .deferred
            } catch { return .deferred }
        case .joined(let reader, let session):
            do {
                _ = try await sendChatMessage(text: "", sessionID: session, correlationID: message.id,
                    metadata: ["kind": "final", "live": "true", "readBy": reader, "transport": "icloud", "source": "mac",
                               "replyTo": route.replyTo, "targetSourceKey": route.routeKey],
                    messageID: Self.noPostPublicationID(message.id))
                return await Self.finishChat(message, dataRoot: dataRoot) ? .handled : .deferred
            } catch {
                syncStatus = "Phone outcome delivery remains owed: \(error.localizedDescription)"
                return .deferred
            }
        case .completed:
            return .handled
        case .collision:
            return await sendIncomingRejection(message, reason: "message_id_collision", routeKey: route.routeKey) ? .rejected : .deferred
        case .stale:
            return await sendIncomingRejection(message, reason: Date() > message.timestamp ? "request_expired" : "clock_ahead",
                                               routeKey: route.routeKey) ? .rejected : .deferred
        case .unavailable:
            syncStatus = "iPhone request record unavailable — retaining request for retry"
            return .deferred
        case .interrupted:
            if let resent = await resendSavedReply(message, route: route, dataRoot: dataRoot) { return resent ? .handled : .deferred }
            do {
                let record = try await sync.storage.perform { try Self.readChat(message.id, dataRoot: dataRoot) }
                let session = record.assistantSessionId ?? message.sessionID
                guard let session else { return .deferred }
                guard let response = try await TurnRunner.savedReply(dataRoot: dataRoot, sessionId: session, runId: message.id) else {
                    if try await Self.putBackInLine(message, session: session, dataRoot: dataRoot) { break }
                    syncStatus = "iPhone reply outcome is unknown — retained request awaits the run owner's terminal evidence."
                    return .deferred
                }
                guard try await recoverReply(response,
                    route: AgentBridgeCompletionRoute(surface: "ios", sessionId: session,
                        sourceKey: route.routeKey, replyTo: route.replyTo, correlationId: message.id)) != .owed else { return .deferred }
                return .handled
            } catch { return .deferred }
        case .unreadable:
            return await sendIncomingRejection(message, reason: "unknown_outcome", routeKey: route.routeKey) ? .handled : .deferred
        case .reserved:
            break
        }
        if let resent = await resendSavedReply(message, route: route, dataRoot: dataRoot) { return resent ? .handled : .deferred }
        guard isSetUp, generation == setupGeneration, let messageHandler else { return .deferred }
        guard await messageHandler(message, route),
              await Self.finishChat(message, dataRoot: dataRoot) else { return .deferred }
        return .delivered
    }
    @discardableResult
    public func repairReceive() async {
        await claimPhonePairing()
        await sync.zone.wake("read")
    }
    func startDeviceReceiveBeat() {
        guard deviceReceiveBeatTask == nil, isSetUp, deviceTransport != nil else { return }
        let generation = setupGeneration
        deviceReceiveBeatTask = Task {
            defer {
                deviceReceiveBeatTask = nil
                if isSetUp, generation != setupGeneration { startDeviceReceiveBeat() }
            }
            while !Task.isCancelled, isSetUp, generation == setupGeneration {
                guard let ck = deviceTransport else { return }
                var pause = NAMacPresence.receiveInterval
                if !phonePairingSettled || pairingPublicationOwed {
                    pause = await claimPhonePairing().flatMap(DeviceSyncError.retryAfter) ?? pause
                    if !phonePairingSettled {
                        let why = ["this Mac does not hold the phone's pairing yet", deviceReceiveNote].filter { !$0.isEmpty }
                        OrganPulse.record("icloud_drain", .held, note: why.joined(separator: "; "), cadence: nil)
                    }
                }
                await answerWhatIsHeld()
                await publishOwedOutcomes()
                startDeviceRetentionSweepIfIdle(ck)
                do { try await Task.sleep(for: .seconds(pause)) }
                catch { return }
            }
        }
    }

    func noteRead(_ found: Int) async {
        guard isSetUp, !phonePairedElsewhere else { return }
        doctorTransportHealth = .available
        if accountFailure != nil || accountFailureReadError != nil { await clearAccountFailure() }
        guard found > 0 || lastReadPulseAt.map({ Date().timeIntervalSince($0) >= NAMacPresence.receiveInterval }) ?? true else { return }
        lastReadPulseAt = Date()
        OrganPulse.record("icloud_drain", found: found, note: deviceReceiveNote, cadence: nil)
    }

    func noteRead(_ failure: any Error) async {
        guard isSetUp, !phonePairedElsewhere, !(failure is CancellationError) else { return }
        nativeLog("[iCloudBridge] conversation read failed: %@", failure.localizedDescription)
        doctorTransportHealth = Self.transportHealth(failure)
        if case .account(let account) = failure as? DeviceSyncError { await recordAccountFailure(account) }
    }

    nonisolated static func loadAccountFailure(from url: URL) throws -> DeviceSyncAccountFailure? {
        do { return try JSONDecoder().decode(DeviceSyncAccountFailure.self, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    func recordAccountFailure(_ failure: DeviceSyncAccountFailure) async {
        accountFailureGeneration &+= 1
        accountFailure = failure
        accountFailureReadError = nil
        syncStatus = DeviceSyncAccountFailure.macMessage
        let url = ICloudSyncStatePaths.accountFailure(dataRoot: sync.dataRoot)
        await sync.storage.perform {
            guard (try? Self.loadAccountFailure(from: url)) != failure else { return }
            do {
                try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(failure), to: url)
            } catch { nativeLog("[iCloudBridge] could not persist account failure: %@", error.localizedDescription) }
        }
    }
    func clearAccountFailure() async {
        accountFailureGeneration &+= 1
        let generation = accountFailureGeneration
        let url = ICloudSyncStatePaths.accountFailure(dataRoot: sync.dataRoot)
        let cleared = await sync.storage.perform {
            if FileManager.default.fileExists(atPath: url.path) {
                do { try FileManager.default.removeItem(at: url) }
                catch {
                    nativeLog("[iCloudBridge] could not clear account failure: %@", error.localizedDescription)
                    return false
                }
            }
            return true
        }
        guard cleared, generation == accountFailureGeneration,
              accountFailure != nil || accountFailureReadError != nil else { return }
        accountFailure = nil
        accountFailureReadError = nil
        syncStatus = "CloudKit account fault cleared"
    }
    private func startDeviceRetentionSweepIfIdle(_ ck: CloudKitDeviceTransport) {
        guard isSetUp, deviceRetentionSweepTask == nil else { return }
        let generation = setupGeneration
        deviceRetentionSweepTask = Task(priority: .utility) { [weak self] in
            do { try await ck.sweepExpiredRecords() }
            catch {
                if let self, self.isSetUp, self.setupGeneration == generation {
                    self.syncStatus = "CloudKit retention could not finish: \(error.localizedDescription)"
                }
                nativeLog("[iCloudBridge] retention failed: %@", error.localizedDescription)
            }
            self?.deviceRetentionSweepTask = nil
        }
    }
}
