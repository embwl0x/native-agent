import Darwin
import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `iCloudSyncEngine+Transactions.swift` | Signed envelope retention, pairing reconciliation, mailbox recovery and completion-held persistence |

extension iCloudSyncEngine {
    nonisolated static func readActionMailboxFile(at file: URL) throws -> Data? {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: file.path)
        } catch {
            let failure = error as NSError
            if failure.domain == NSCocoaErrorDomain,
               failure.code == NSFileNoSuchFileError || failure.code == NSFileReadNoSuchFileError { return nil }
            throw error
        }
        return try coordinatedRead(file, options: [.withoutChanges])
    }

    nonisolated static func reconcileActionsForConnectionRepair(
        transactions: URL?, responses: URL?, currentSecret: Data? = nil
    ) async throws {
        try await VolumeIO.run {
            let manager = FileManager.default
            func files(in directory: URL?) throws -> [URL] {
                guard let directory, manager.fileExists(atPath: directory.path) else { return [] }
                return try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "json" }
            }
            func removeIfPresent(_ file: URL?) throws {
                guard let file, manager.fileExists(atPath: file.path) else { return }
                try manager.removeItem(at: file)
            }
            let pendingDirectory = transactions?.appendingPathComponent("pending-actions", isDirectory: true)
            let pendingFiles = try files(in: pendingDirectory)
            let pendingActions = try pendingFiles.map { file in
                let saved = try PendingAction(VolumeIO.contents(of: file))
                let data = saved.body, action = saved.action
                guard let signature = action.signature else {
                    throw SyncError.persistence("A pending action has no verifiable pairing signature.")
                }
                return (action, try BridgeMessage.innerActionCanonicalBody(data), signature)
            }
            let ledgerFiles = try files(in: transactions)
            let records = try ledgerFiles.map {
                try JSONDecoder().decode(ICloudTransactionRecord.self, from: VolumeIO.contents(of: $0))
            }
            guard let currentSecret else { return }
            var staleMessageIDs = Set<String>()
            var staleFiles: [URL] = []
            for (file, retained) in zip(pendingFiles, pendingActions) {
                let (action, canonical, signature) = retained
                let expected = BridgeMessage.hmacHex(of: canonical, secret: currentSecret)
                guard signature.lowercased() != expected else { continue }
                staleMessageIDs.insert(action.msgId)
                staleFiles.append(file)
            }
            for (file, record) in zip(ledgerFiles, records) {
                guard record.direction == "ios_to_mac", !isTerminalTransactionState(record.state),
                      staleMessageIDs.contains(record.msgId ?? record.id) else { continue }
                var retired = record
                retired.state = "orphaned"
                retired.updatedAt = NativeTimestampFormat.plainZulu(Date())
                retired.lastError = "Connection repaired; this action belongs to the previous pairing."
                try JSONEncoder().encode(retired).write(to: file, options: .atomic)
                staleMessageIDs.insert(record.msgId ?? record.id)
            }
            for file in staleFiles { try removeIfPresent(file) }
            for messageID in staleMessageIDs {
                guard UUID(uuidString: messageID) != nil else { continue }
                try removeIfPresent(responses?.appendingPathComponent("\(messageID).json"))
            }
        }
    }

    func persistCloudKitActionResponse(
        _ text: String,
        actionID: String
    ) async -> Bool {
        do { try await openMailbox() }
        catch { syncError = error.localizedDescription; return false }
        guard UUID(uuidString: actionID) != nil,
              let responsesDir,
              let data = text.data(using: .utf8) else {
            syncError = "CloudKit action response has no valid mailbox identity or initialized storage."
            return false
        }
        let url = responsesDir.appendingPathComponent("\(actionID).json")
        do {
            let action = try await VolumeIO.run {
                let response = try JSONDecoder().decode([String: String].self, from: data)
                guard let action = response["action"], !action.isEmpty else {
                    throw SyncError.persistence("CloudKit action response omitted its action identity.")
                }
                if try Self.readActionMailboxFile(at: url) == data { return action }
                try data.write(to: url, options: .atomic)
                return action
            }
            ActionResponseWaiters.shared.signal(actionID)
            _ = try await pollResponse(msgId: actionID, expectedAction: action,
                                   settlesAnswersFromPreviousPairing: true)
            return true
        } catch {
            syncError = "Couldn\u{2019}t read your Mac\u{2019}s reply: \(error.localizedDescription)"
            return false
        }
    }

    func settleUnobservedActionResponses(budget: OperationWaitBudget = .init()) async {
        guard let transactionDir else { return }
        let generation = lifecycleGeneration
        let recovered: (pending: [(String, String)], stops: [String: Date], gaps: [String])
        do { recovered = try await VolumeIO.run(budget: budget) {
            let enumerator = try FileManager.default.contentsOfDirectory(atPath: transactionDir.path)
            var pending: [(String, String)] = []
            var gaps: [String] = []
            var stops: [String: Date] = [:]
            var recorded = Set<String>()
            for name in enumerator.filter({ $0.hasSuffix(".json") }).sorted() {
                do {
                    let file = transactionDir.appendingPathComponent(name)
                    let record = try JSONDecoder().decode(ICloudTransactionRecord.self, from: VolumeIO.contents(of: file))
                    if let id = record.msgId { recorded.insert(id) }
                    guard record.direction == "ios_to_mac",
                          !Self.isTerminalTransactionState(record.state) else { continue }
                    guard let messageID = record.msgId else {
                        throw SyncError.persistence("Pending action has no message identity.")
                    }
                    pending.append((messageID, record.action))
                    if record.action == "cancelChat", ["queued", "outcome_unknown"].contains(record.state), record.response == nil {
                        stops[messageID] = record.retryAfter ?? .distantPast
                    }
                } catch { gaps.append("\(name): \(error.localizedDescription)") }
            }
            let directory = transactionDir.appendingPathComponent("pending-actions", isDirectory: true)
            if FileManager.default.fileExists(atPath: directory.path) {
                for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    where file.pathExtension == "json" && !recorded.contains(file.deletingPathExtension().lastPathComponent) {
                    do {
                        let saved = try PendingAction(VolumeIO.contents(of: file))
                        if saved.action.action == "cancelChat" { stops[saved.action.msgId] = .distantPast }
                    } catch { gaps.append("\(file.lastPathComponent): \(error.localizedDescription)") }
                }
            }
            return (pending, stops, gaps)
        } } catch {
            syncError = """
                Pending action recovery could not read its transaction evidence: \(error.localizedDescription). Saved actions remain pending; repair \(PhoneDevice.name) \
                transaction storage before retrying recovery.
                """
            return
        }
        guard generation == lifecycleGeneration, !Task.isCancelled else { return }
        uncertainStops.merge(recovered.stops) { max($0, $1) }
        resumeStops()
        var gaps = recovered.gaps
        for (msgId, action) in recovered.pending where recovered.stops[msgId] == nil {
            guard generation == lifecycleGeneration, !Task.isCancelled else { return }
            if budget.expired {
                NSLog("[iCloudSync] launch recovery budget ended; %ld unsettled sends stay retained until their responses arrive",
                      recovered.pending.count)
                break
            }
            do {
                _ = try await pollResponse(msgId: msgId, expectedAction: action, settlesAnswersFromPreviousPairing: true, budget: budget)
            } catch { gaps.append("\(msgId): \(error.localizedDescription)") }
        }
        guard generation == lifecycleGeneration, !Task.isCancelled else { return }
        if !gaps.isEmpty { syncError = "Action mailbox recovery is incomplete: " + gaps.joined(separator: ". ") }
    }

    private struct PendingAction: Sendable {
        let body: Data
        let action: InboxAction
        let letter: BridgeMessage?

        private struct Header: Decodable { let sender: String? }

        init(_ data: Data) throws {
            let decoder = JSONDecoder()
            if try decoder.decode(Header.self, from: data).sender != nil {
                let message = try decoder.decode(BridgeMessage.self, from: data)
                letter = message
                body = Data(message.text.utf8)
            } else {
                letter = nil
                body = data
            }
            action = try decoder.decode(InboxAction.self, from: body)
        }

        func verified(with secret: Data) throws -> BridgeMessage {
            guard let signature = action.signature, let date = NativeTimestampFormat.parseISO8601FractionalFirst(action.createdAt),
                  BridgeMessage.innerActionSignatureError(data: body, signature: signature, secret: { secret }) == nil else {
                throw SyncError.persistence("The saved action doesn’t match this pairing.")
            }
            let metadata = ["kind": "icloud_action", "actionId": action.msgId]
            if let letter {
                guard letter.id == action.msgId, letter.sender == "ios", letter.metadata == metadata, letter.verifySignature(secret: secret)
                else { throw SyncError.persistence("I couldn’t verify the saved letter.") }
                return letter
            }
            return try BridgeMessage.make(id: action.msgId, sender: "ios", text: String(decoding: body, as: UTF8.self),
                                          metadata: metadata, timestamp: date).signed(with: secret)
        }
    }

    func retainedCloudKitAction(
        _ requested: InboxAction,
        secret: Data,
        intentionalNewRequest: Bool, retainedOnly: Bool
    ) async throws -> (InboxAction, BridgeMessage, Bool) {
        guard let transactionDir else { throw SyncError.notSetup }
        let directory = transactionDir.appendingPathComponent("pending-actions", isDirectory: true)
        let retained: (InboxAction, BridgeMessage)? = try await VolumeIO.run {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var matching: PendingAction?
            var ambiguous = false
            let files = retainedOnly ? [directory.appendingPathComponent("\(requested.msgId).json")]
                : try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "json" {
                let saved: PendingAction
                do { saved = try PendingAction(VolumeIO.contents(of: file)) }
                catch {
                    guard requested.action == "cancelChat", file.deletingPathExtension().lastPathComponent != requested.msgId else { throw error }
                    NSLog("[iCloudSync] a pending action could not be read during Stop: %@", error.localizedDescription)
                    continue
                }
                let retained = saved.action
                if retained.msgId == requested.msgId {
                    guard retained.transactionId == requested.transactionId,
                          retained.clientId == requested.clientId,
                          retained.action == requested.action,
                          retained.createdAt == requested.createdAt,
                          retained.protocolVersion == requested.protocolVersion,
                          retained.payload == requested.payload else {
                        throw SyncError.persistence("The action message ID already belongs to a different pending request.")
                    }
                    return (retained, try saved.verified(with: secret))
                }
                if !retainedOnly, !intentionalNewRequest, retained.clientId == requested.clientId,
                   retained.action == requested.action, retained.payload == requested.payload {
                    if matching != nil { ambiguous = true }
                    matching = saved
                }
            }
            guard !ambiguous else {
                throw SyncError.persistence("Multiple pending actions match this request; retry with the original message identity.")
            }
            guard let matching else { return nil }
            return (matching.action, try matching.verified(with: secret))
        }
        if let retained { return (retained.0, retained.1, true) }
        guard !retainedOnly else { throw SyncError.persistence("The saved action is no longer pending.") }
        let body = try await PhoneSigningIdentity.shared.signedActionData(requested, secret: secret)
        return try await VolumeIO.run {
            let letter = try PendingAction(body).verified(with: secret)
            let data = try JSONEncoder().encode(letter)
            let file = directory.appendingPathComponent("\(requested.msgId).json")
            try data.write(to: file, options: .atomic)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.synchronize()
            guard try VolumeIO.contents(of: file) == data else {
                throw SyncError.persistence("The pending action could not be verified after saving.")
            }
            return (requested, letter, false)
        }
    }

    func pendingCloudKitAction(msgId: String, budget: OperationWaitBudget = .init()) async throws -> InboxAction? {
        guard UUID(uuidString: msgId) != nil else { throw SyncError.persistence("Invalid pending action identity.") }
        guard let transactionDir else { throw SyncError.notSetup }
        let file = transactionDir.appendingPathComponent("pending-actions/\(msgId).json")
        return try await VolumeIO.run(budget: budget) {
            guard let data = try Self.readActionMailboxFile(at: file) else { return nil }
            let action = try PendingAction(data).action
            guard action.msgId == msgId else { throw SyncError.persistence("Pending action filename and message identity disagree.") }
            return action
        }
    }

    func settleAnswerFromPreviousPairing(msgId: String, transactionId: String, action: String, budget: OperationWaitBudget = .init()) async throws {
        try await writeTransaction(
            id: transactionId,
            action: action,
            state: "orphaned",
            error: "Answered under a previous pairing key; this \(PhoneDevice.name) has paired again since.",
            msgId: msgId,
            budget: budget
        )
    }

    func retirePendingCloudKitAction(msgId: String, budget: OperationWaitBudget = .init()) async throws {
        guard UUID(uuidString: msgId) != nil, let transactionDir else { return }
        let file = transactionDir.appendingPathComponent("pending-actions/\(msgId).json")
        try await VolumeIO.run(budget: budget) {
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    func writeTransaction(
        id: String,
        action: String,
        state: String,
        attempts: Int = 0,
        error: String? = nil,
        response: [String: String]? = nil,
        msgId: String? = nil,
        retryAfter: Date? = nil,
        budget: OperationWaitBudget = .init()
    ) async throws {
        guard let transactionDir else {
            throw SyncError.persistence("iCloud transaction ledger is not initialized.")
        }
        guard !budget.expired else { throw budget.cancellationError }
        let result: Result<Void, SyncError> = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let write = Result<Void, Error> {
                    let now = NativeTimestampFormat.plainZulu(Date())
                    let url = transactionDir.appendingPathComponent("\(id).json")
                    let stripe = id.utf8.reduce(UInt(0)) { ($0 &* 31 &+ UInt($1)) % 16 }
                    let lockURL = transactionDir.appendingPathComponent(".transaction-\(stripe).lock")
                    let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
                    guard descriptor >= 0 else {
                        throw SyncError.persistence("Could not open the action transaction lock.")
                    }
                    defer { close(descriptor) }
                    guard flock(descriptor, LOCK_EX) == 0 else {
                        throw SyncError.persistence("Could not acquire the action transaction lock.")
                    }
                    defer { flock(descriptor, LOCK_UN) }
                    let existingData = FileManager.default.fileExists(atPath: url.path)
                        ? try Self.coordinatedRead(url, options: [.withoutChanges]) : nil
                    let existing: ICloudTransactionRecord?
                    do { existing = try existingData.map { try JSONDecoder().decode(ICloudTransactionRecord.self, from: $0) } }
                    catch {
                        throw SyncError.persistence("iCloud transaction \(id) could not decode existing state: \(error.localizedDescription)")
                    }

                    guard var record = ICloudTransactionRecord(merging: existing, id: id, action: action, state: state,
                        at: existing?.updatedAt ?? now, attempts: attempts, error: error, response: response, msgId: msgId) else {
                        throw SyncError.persistence("The saved transaction \(id) belongs to a different request.")
                    }
                    record.retryAfter = retryAfter
                    if existing?.response != nil && ["queued", "sent", "outcome_unknown"].contains(state) { return }
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
                    if let existingData, try encoder.encode(record) == existingData { return }
                    record.updatedAt = now
                    let data = try encoder.encode(record)
                    try Self.writeAndVerifyTransaction(data, expected: record, to: url)
                }
                continuation.resume(returning: write.mapError { failure in
                    failure as? SyncError ?? .persistence("iCloud transaction \(id) state \(state) was not persisted: \(failure.localizedDescription)")
                })
            }
        }
        try result.get()
    }

    func persistTerminalSendFailure(
        transactionID: String,
        action: String,
        sendError: Error
    ) async throws {
        do {
            try await writeTransaction(
                id: transactionID,
                action: action,
                state: "send_failed",
                attempts: 1,
                error: sendError.localizedDescription
            )
        } catch {
            throw SyncError.persistence(
                "iCloud send failed (\(sendError.localizedDescription)) and its terminal receipt could not be persisted (\(error.localizedDescription))."
            )
        }
    }

    private nonisolated static func writeAndVerifyTransaction(
        _ data: Data,
        expected: ICloudTransactionRecord,
        to url: URL
    ) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var writeError: Error?
        coordinator.coordinate(writingItemAt: url, options: [.forReplacing], error: &coordinationError) { writeURL in
            do {
                try data.write(to: writeURL, options: .atomic)
                let handle = try FileHandle(forWritingTo: writeURL)
                defer { try? handle.close() }
                try handle.synchronize()
            } catch {
                writeError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SyncError.persistence("iCloud transaction \(expected.id) disappeared after write.")
        }
        let persistedData = try coordinatedRead(url, options: [.withoutChanges])
        guard persistedData == data else {
            throw SyncError.persistence(
                "iCloud transaction \(expected.id) failed read-back verification for state \(expected.state)."
            )
        }
    }

}
