import Foundation
// Blueprint: | `PersistenceCoreError.swift` | Checked persistence failures and error wording |

public enum PersistenceCoreError: Error, Equatable {
    case nonFiniteFloat(Double, path: String)
    case ioFailure(String)
    /// Preserve malformed source bytes; quarantine identifies a private copy when one could be written.
    case corruptJSON(path: String, quarantine: String?)
}

extension PersistenceCoreError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .ioFailure(let message): return message
        case .nonFiniteFloat: return nil
        case .corruptJSON(let path, let quarantine):
            return "\(path) is not valid JSON; original retained; "
                + (quarantine.map { "quarantine copy: \($0)" } ?? "quarantine copy could not be written")
        }
    }
}
