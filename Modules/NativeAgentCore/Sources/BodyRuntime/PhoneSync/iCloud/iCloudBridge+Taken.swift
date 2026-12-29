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
    var pickup: String?
    var device: String?
}

extension iCloudBridge {
    private nonisolated static func takenFolder(_ dataRoot: URL) -> URL {
        ICloudSyncStatePaths.stateDirectory(dataRoot: dataRoot).appendingPathComponent("taken", isDirectory: true)
    }

    private nonisolated static func takenFolders(_ secret: Data, _ dataRoot: URL) -> [URL] {
        let all = takenFolder(dataRoot)
        return [all.appendingPathComponent(BridgeMessage.pairingFingerprint(secret) ?? "", isDirectory: true), all]
    }

    private nonisolated static func takenFile(_ id: String) -> String { SHA256Hex.of(utf8: id) + ".json" }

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
        return Array(held.values)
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

    func answer(_ taken: TakenPhoneMessage, under secret: Data) async -> Bool {
        let message = taken.message
        guard isSetUp, speaksToPhone, takenInFlight[message.id] == nil else { return false }
        takenInFlight[message.id] = message.sessionID ?? message.id
        defer { takenInFlight[message.id] = nil }
        guard (try? await currentPairing()) == secret else { return false }
        let delivery = await deliverIncomingChat(message, expires: taken.name == nil, device: taken.device)
        guard delivery != .deferred else { return false }
        await sync.zone.registered(message.id)
        let root = sync.dataRoot, zone = sync.zone, storage = sync.storage
        do {
            if delivery != .rejected {
                guard await Self.appendInboundSuccessReceipt(message, transport: "cloudkit", secret: secret, dataRoot: root) else {
                    syncStatus = "iPhone request was handled; its required receipt remains owed."
                    return false
                }
            }
            try await settle {
                try await zone.finished(message, under: secret)
                try await storage.perform { try iCloudBridge.dropTaken(message.id, under: secret, dataRoot: root) }
            }
            lastSyncAt = Date()
            syncStatus = "Processed iPhone request (CloudKit)"
            return true
        } catch {
            syncStatus = "The iPhone's message was answered, but this Mac could not settle its record: \(error.localizedDescription)"
            return false
        }
    }
}
