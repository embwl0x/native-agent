import Foundation
// Blueprint: | `DispatcherError.swift` | Connector dispatch admission and ledger failures |

public enum DispatcherError: Error, LocalizedError, Equatable {
    case missingTool
    case ledgerFailure(String)

    public var errorDescription: String? {
        switch self {
        case .missingTool: return "An action name is required."
        case .ledgerFailure(let m): return "dispatcher: ledger write failed: \(m)"
        }
    }
}
