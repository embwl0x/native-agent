import Foundation
import PersistenceCore
// Blueprint: | `SenseMaterial.swift` | Admitted native page or bounded source material, and the file a source address names |

public enum SenseMaterial: Sendable {
    case accessibility(JSONValue)
    case file(path: String, bytes: Int, data: Data? = nil)
    case pageSnapshot(JSONValue)
    case text(String)

    public static let maximumFileBytes = 16 * 1_024 * 1_024
    public static let packageExtensions: Set<String> = ["pages", "numbers", "key", "rtfd"]

    package static func requestedFilePath(_ address: String) throws -> String? {
        if address.hasPrefix("{") {
            return try JSONValue.parse(Data(address.utf8)).objectValue?["path"]?.stringValue
        }
        if address.hasPrefix("file:"), let base = address.split(separator: "#", maxSplits: 1).first,
           base.dropFirst(5).lowercased().hasPrefix("%2f") {
            return base.dropFirst(5).removingPercentEncoding
        }
        return address
    }

    package static func absoluteFileIdentity(_ raw: String) -> String? {
        let path = NativeAgentWorkspaceRoot.fileSpelling(raw)
        guard path.hasPrefix("/") else { return nil }
        return NativeAgentWorkspaceRoot.canonicalFileURL(URL(fileURLWithPath: path)).path
    }
}
