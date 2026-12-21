import Foundation
// Blueprint: | `DreamREMCycleError.swift` | Name checked diary and cycle failures |

public enum DreamREMCycleError: Error, LocalizedError {
    case underlying(String)
    case remDecodeFailure(String)
    case cycleDisabled(error: String, detail: String)
    case afterDreaming(String, [DreamReport.Dreamt])

    public var errorDescription: String? {
        switch self {
        case .underlying(let m), .remDecodeFailure(let m): return "dream/rem: \(m)"
        case .cycleDisabled(_, let detail): return "dream/rem: \(detail)"
        case .afterDreaming(let failure, _): return "dream/rem: \(failure)"
        }
    }
}

