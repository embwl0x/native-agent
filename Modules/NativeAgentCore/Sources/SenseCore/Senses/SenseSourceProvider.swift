import PersistenceCore
import Foundation
// Blueprint: | `SenseSourceProvider.swift` | Sense source read, change watch and file-read reporting ports |

public protocol SenseSourceProvider: Sendable {
    func material(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> SenseMaterial
}

/// Whole-file receipts count package member bytes and hash both names and content for version identity.
public protocol SenseFileReadReporting: SenseSourceProvider {
    func didReadFile(path: String, bytes: Int, version: String, data: Data) async
}

/// Every observed material must pass current read gates; unsupported corners must fail rather than pretend to watch.
public protocol SenseSourceWatchingProvider: SenseSourceProvider {
    func changes(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> AsyncStream<SenseSourceChange>
}

/// A failed reading is not an empty snapshot; admitted file material and checked membership share one owner.
public enum SenseSourceChange: Sendable {
    case changed(SenseMaterial, files: [String: [Int64]]? = nil, edge: FileChangeEvents.Change? = nil)
    /// Only gated ENOENT proves root absence and empty membership, distinct from a material failure.
    case absent(edge: FileChangeEvents.Change?)
    case unavailable(SenseFailure)
}
