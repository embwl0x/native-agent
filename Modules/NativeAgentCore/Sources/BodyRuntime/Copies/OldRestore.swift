import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `OldRestore.swift` | The restore an earlier version left unfinished in `backups/restore-intent.json`: which point it was going back to, what it had begun to replace and the safety copy it named |

struct OldRestore: Decodable, Sendable {
    enum State: String, Decodable, Sendable { case staged, applying }

    let transactionID: UUID
    let targetID: String
    let safetyBackupID: String?
    let targetManifestSHA256: String?
    let safetyManifestSHA256: String?
    let state: State
    let begun: [String]?

    private static func url(_ root: URL) -> URL { root.appendingPathComponent("backups/restore-intent.json") }

    static func read(_ root: URL) throws -> OldRestore? {
        guard let bytes = try CopyFiles.smallFile(url(root), limit: 16 * 1_048_576) else { return nil }
        let old = try JSONDecoder().decode(OldRestore.self, from: bytes)
        let receipt = root.appendingPathComponent("backups/restore-receipt-\(old.transactionID.uuidString).json")
        return try CopyFiles.exists(receipt) ? nil : old
    }

    func pointToOpen(in root: URL) -> String? {
        let id = state == .staged ? targetID : safetyBackupID
        let digest = state == .staged ? targetManifestSHA256 : safetyManifestSHA256
        guard let id, UUID(uuidString: id)?.uuidString.lowercased() == id, let digest else { return nil }
        let place = CopyPlace.onThisMac(root)
        let point = place.folder.appendingPathComponent(id)
        do {
            guard try CopyFiles.isFolder(place.folder), try CopyFiles.isFolder(point),
                  let bytes = try CopyFiles.smallFile(point.appendingPathComponent(CopyManifest.filename), limit: CopyManifest.byteLimit),
                  SHA256Hex.of(bytes) == digest, try CopyManifest.decode(bytes).id == id else { return nil }
            return "page:trust/" + id
        } catch {
            nativeLog("[going-back] restore point %@: %@", id, error.localizedDescription)
            return nil
        }
    }

    static func letGo(in life: URL) throws {
        guard try CopyFiles.isFolder(life.appendingPathComponent("backups")), try CopyFiles.exists(url(life)) else { return }
        try FileManager.default.removeItem(at: url(life))
    }
}
