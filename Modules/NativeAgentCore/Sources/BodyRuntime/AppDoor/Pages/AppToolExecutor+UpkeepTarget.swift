import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+UpkeepTarget.swift` | The copy an act names, or the ones it could have named |

extension AppToolExecutor {
    public struct CopyRefusal: Error { public let value: JSONValue }

    public static func copyTarget(_ input: [String: JSONValue], dataRoot: URL) async -> Result<String, CopyRefusal> {
        let id = input["id"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        do {
            return try await VolumeIO.run(on: .copies) { () throws -> Result<String, CopyRefusal> in
                if try NextLife.ready(beside: dataRoot)?.copy == id { return .success(id) }
                let shelf = CopyShelf.read(dataRoot)
                if let copy = shelf.copy(id) { return .success(copy.id) }
                let missing = CopyMissing(id: id, offered: shelf.mine + shelf.others.flatMap(\.copies))
                return .failure(CopyRefusal(value: .object([
                    "status": .string("failed"), "effects": .string("none"), "reason": .string("backup_not_found"), "argument_path": .string("args.id"),
                    "detail": .string(([missing.localizedDescription] + shelf.troubles).joined(separator: " ")),
                    "backups": .array(missing.offered.prefix(8).map {
                        .object(["id": .string($0.id), "created_at": .string(NativeTimestampFormat.fractionalZulu($0.at))])
                    }),
                ])))
            }
        } catch {
            return .failure(CopyRefusal(value: .object(["status": .string("failed"), "effects": .string("none"), "reason": .string("backups_unavailable"),
                "detail": .string("Copies could not be read: \(error.localizedDescription). Nothing was changed.")])))
        }
    }
}
