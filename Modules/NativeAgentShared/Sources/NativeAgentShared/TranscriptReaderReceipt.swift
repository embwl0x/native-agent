import Foundation
// Blueprint: | `TranscriptReaderReceipt.swift` | Press script and reveal acknowledgments |

public enum TranscriptReaderReceipt: Sendable {
    case applied(script: UUID)
    case rejected(script: UUID, cause: String)
    case rebase
    case revealed(row: String)

    public var face: TranscriptReceipt {
        switch self {
        case .applied(let script): .applied(script: script)
        case .rejected(let script, let cause): .rejected(script: script, cause: cause)
        case .rebase: .rebase
        case .revealed(let row): .revealed(row: row)
        }
    }
}
