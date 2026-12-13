import Foundation

// Blueprint: | `DataRootLife+Stamp.swift` | Resolve data root life from its stored stamp |

extension DataRootLife {
    package static let malformedStampReason = "malformed_life_stamp"

    private enum StoredStamp {
        case valid(String)
        case missing
        case malformed

        init(_ value: JSONValue?) {
            switch value {
            case nil: self = .missing
            case .string(let id)? where UUID(uuidString: id)?.uuidString.lowercased() == id: self = .valid(id)
            default: self = .malformed
            }
        }
    }

    package static func stopReason(for stamp: JSONValue?, currentLife: String) -> String? {
        switch StoredStamp(stamp) {
        case .valid(let id): id == currentLife ? nil : stoppedReason
        case .missing: first == currentLife ? nil : stoppedReason
        case .malformed: malformedStampReason
        }
    }
}
