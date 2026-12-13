import PersistenceCore
import Foundation
// Blueprint: | `SenseSourceProvider.swift` | Sense source read, change watch and file-read reporting ports |

public protocol SenseSourceProvider: Sendable {
    func material(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> SenseMaterial
}

public protocol SenseFileReadReporting: SenseSourceProvider {
    func didReadFile(path: String, bytes: Int, version: String, data: Data) async
}

public protocol SenseSourceWatchingProvider: SenseSourceProvider {
    func changes(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> AsyncStream<SenseSourceChange>
}

public enum SenseSourceChange: Sendable {
    public struct FileReading: Sendable {
        package let files: [String: [Int64]]
        let isDirectory: Bool
        package let skippedLinks: Int
        package let events: FileChangeEvents
    }

    case changed(SenseMaterial, file: FileReading? = nil, edge: FileChangeEvents.Change? = nil)
    case absent(edge: FileChangeEvents.Change?, events: FileChangeEvents)
    case unavailable(SenseFailure)

    package static func fileWatchRefusal(at path: String, cause: SenseFailure) -> SenseFailure {
        let limit = ExistingCornersSourceProvider.fileWatchMemberLimit
        let accepted = "Use a direct path within allowed file access. A regular file, a readable folder of at most \(limit) entries, "
            + "or a missing path under an accessible folder can be watched."
        var remedy = cause.remedy?.objectValue ?? ["kind": .string("fix_args"), "next_call": .null]
        let instructions = [remedy["instruction"]?.stringValue, accepted].compactMap { $0 }
        remedy["instruction"] = .string(instructions.joined(separator: " "))
        return SenseFailure(code: "file_watch_unavailable", message: "Could not start the file watch for \(path). \(cause.message)",
            remedy: .object(remedy))
    }
}
