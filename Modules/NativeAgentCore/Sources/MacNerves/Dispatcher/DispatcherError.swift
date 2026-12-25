import Foundation
// Blueprint: | `DispatcherError.swift` | Connector dispatch admission failure |

public enum DispatcherError: Error, LocalizedError, Equatable {
    case missingTool

    public var errorDescription: String? {
        switch self {
        case .missingTool: return "An action name is required."
        }
    }
}
