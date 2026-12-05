import Foundation
import PersistenceCore
// Blueprint: | `ActivityPolicyStore.swift` | Checked activity policy persistence and owner invalidation |

/// Keep policy beside the span DB so wiping the activity-watch directory removes both.
public struct ActivityPolicyStore: Sendable {
    public enum StoreError: Error, LocalizedError, Equatable {
        case unavailable(String)

        public var errorDescription: String? {
            switch self {
            case .unavailable(let detail):
                return """
                    The saved activity policy is unavailable: \(detail). Its bytes were preserved and activity settings cannot be changed \
                    until it is repaired.
                    """
            }
        }
    }

    public let fileURL: URL

    public init(dataRoot: URL) {
        self.fileURL = ActivityWatchPaths.policyURL(dataRoot: dataRoot)
    }

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Missing is the documented safe bootstrap. An existing unreadable,
    /// non-regular, or malformed authority file is unavailable, not "missing".
    public func loadChecked() throws -> ActivityPolicy {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        } catch CocoaError.fileReadNoSuchFile {
            return ActivityPolicy()
        } catch CocoaError.fileNoSuchFile {
            return ActivityPolicy()
        } catch {
            throw StoreError.unavailable(error.localizedDescription)
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw StoreError.unavailable("the path is not a regular file")
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
        } catch {
            throw StoreError.unavailable(error.localizedDescription)
        }
        do {
            return try JSONDecoder().decode(ActivityPolicy.self, from: data)
        } catch {
            throw StoreError.unavailable("the file is malformed")
        }
    }

    public func save(_ policy: ActivityPolicy) throws {
        // A settings mutation may bootstrap a missing file, but it must never
        // overwrite existing bytes that the owner cannot validate.
        _ = try loadChecked()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(policy)
        try SwiftNativePersistenceCore.writeDataAtomicDurable(data, to: fileURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: fileURL.path
        )
    }
}
