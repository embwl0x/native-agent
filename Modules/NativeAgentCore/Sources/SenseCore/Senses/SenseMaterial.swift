import Foundation
import PersistenceCore
// Blueprint: | `SenseMaterial.swift` | Admitted native page or bounded source material |

public enum SenseMaterial: Sendable {
    case accessibility(JSONValue)
    case file(path: String, bytes: Int, data: Data? = nil)
    case pageSnapshot(JSONValue)
    case text(String)

    public static let packageExtensions: Set<String> = ["pages", "numbers", "key", "rtfd"]
}
