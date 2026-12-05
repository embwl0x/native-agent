import Foundation
import PersistenceCore
// Blueprint: | `SenseMaterial.swift` | Admitted native page or bounded source material |

/// Supply raw material through source.read; senses must never touch the operating system directly.
public enum SenseMaterial: Sendable {
    case accessibility(JSONValue)
    /// File bytes must already have passed read admission.
    case file(path: String, bytes: Int, data: Data? = nil)
    case pageSnapshot(JSONValue)
    case text(String)

    /// Treat macOS document packages as a single file despite their directory shape.
    public static let packageExtensions: Set<String> = ["pages", "numbers", "key", "rtfd"]
}
