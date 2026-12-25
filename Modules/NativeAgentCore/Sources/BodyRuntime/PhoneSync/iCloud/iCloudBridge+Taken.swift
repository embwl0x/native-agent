import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `iCloudBridge+Taken.swift` | A phone message is held on this Mac before it is answered: its turn runs beside the reads, a relaunch finds it again, no turn holds back another message, and it belongs to the pairing it was signed with, whose phone alone it is answered for |

struct TakenPhoneMessage: Codable, Sendable {
    var message: BridgeMessage
    var name: String?
    var isOurs = true
}

extension iCloudBridge {
    private nonisolated static func takenFolder(_ dataRoot: URL) -> URL {
        ICloudSyncStatePaths.stateDirectory(dataRoot: dataRoot).appendingPathComponent("taken", isDirectory: true)
    }

    private nonisolated static func takenFolders(_ secret: Data, _ dataRoot: URL) -> [URL] {
        let all = takenFolder(dataRoot)
        return [all.appendingPathComponent(BridgeMessage.pairingFingerprint(secret) ?? "", isDirectory: true), all]
    }

    private nonisolated static func takenFile(_ id: String) -> String { MacSyncSnapshotIntegrity.digest(Data(id.utf8)) + ".json" }

    nonisolated static func takenMessages(under secret: Data, dataRoot: URL) throws -> [TakenPhoneMessage] {
        var held: [String: TakenPhoneMessage] = [:]
        for folder in takenFolders(secret, dataRoot) {
            let files: [URL]
            do { files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
            catch CocoaError.fileReadNoSuchFile { continue }
            for file in files where file.pathExtension == "json" {
                do {
                    let taken = try JSONDecoder().decode(TakenPhoneMessage.self, from: Data(contentsOf: file))
                    guard held[taken.message.id] == nil, taken.message.verifySignature(secret: secret) else { continue }
                    held[taken.message.id] = taken
                } catch { nativeLog("[iCloudBridge] a taken phone message could not be read: %@", error.localizedDescription) }
            }
        }
        return held.values.sorted { $0.message.timestamp < $1.message.timestamp }
    }

    nonisolated static func keepTaken(_ taken: TakenPhoneMessage, under secret: Data, dataRoot: URL) throws {
        let url = takenFolders(secret, dataRoot)[0].appendingPathComponent(takenFile(taken.message.id))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(taken), to: url)
    }

    nonisolated static func dropTaken(_ id: String, under secret: Data, dataRoot: URL) throws {
        for folder in takenFolders(secret, dataRoot) {
            do { try FileManager.default.removeItem(at: folder.appendingPathComponent(takenFile(id))) }
            catch CocoaError.fileNoSuchFile {}
        }
    }

    private func currentPairing() async throws -> Data {
        try await sync.storage.perform { try PairingSecret.requireExistingSecret() }
    }

    func isAnswering(_ session: String) -> Bool { takenInFlight.values.contains(session) }

    func answerWhatIsHeld() async {
        let root = sync.dataRoot
        do {
            let secret = try await currentPairing()
            for taken in try await sync.storage.perform({ try Self.takenMessages(under: secret, dataRoot: root) }) where taken.isOurs {
                answer(taken, under: secret)
            }
        } catch { syncStatus = "The iPhone's messages held on this Mac could not be read: \(error.localizedDescription)" }
    }

    func answer(_ taken: TakenPhoneMessage, under secret: Data) {
        let message = taken.message, line = message.sessionID ?? message.id
        guard takenInFlight[message.id] == nil else { return }
        guard isSetUp else {
            phoneArrivals.leave(message.id, in: line)
            return
        }
        takenInFlight[message.id] = line
        let ordered = !UserMessageIntentSignals.isControlHandoff(message.text)
        if ordered { phoneArrivals.join(message.id, in: line) }
        Task {
            defer { takenInFlight[message.id] = nil }
            if ordered { await phoneArrivals.reach(message.id, in: line) }
            guard (try? await currentPairing()) == secret else {
                phoneArrivals.leave(message.id, in: line)
                return
            }
            let delivery = await deliverIncomingChat(message, expires: taken.name == nil)
            phoneArrivals.leave(message.id, in: line)
            guard delivery != .deferred else { return }
            await finish(message, delivery, under: secret)
        }
    }

    private func finish(_ message: BridgeMessage, _ delivery: IncomingChatDelivery, under secret: Data) async {
        let root = sync.dataRoot, zone = sync.zone, storage = sync.storage
        do {
            if delivery != .rejected {
                guard await Self.appendInboundSuccessReceipt(message, transport: "cloudkit", secret: secret, dataRoot: root) else {
                    syncStatus = "iPhone request was handled; its required receipt remains owed."
                    return
                }
            }
            try await settle {
                try await zone.finished(message, under: secret)
                try await storage.perform { try iCloudBridge.dropTaken(message.id, under: secret, dataRoot: root) }
            }
            lastSyncAt = Date()
            syncStatus = "Processed iPhone request (CloudKit)"
        } catch {
            syncStatus = "The iPhone's message was answered, but this Mac could not settle its record: \(error.localizedDescription)"
        }
    }
}
