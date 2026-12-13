import Foundation
import NativeAgentCore
// Blueprint: | `EmbeddingError.swift` | Checked embedding setup, loading and inference errors |

public enum EmbeddingError: Error, LocalizedError {
    case modelNotFound(path: String)
    case modelNotLoaded(reason: String)
    case invalidModelURL(reason: String)
    case installedModelUnusable(manifest: String, reason: String)

    public var failure: ToolFailureError {
        switch self {
        case .modelNotFound(let p):
            return MemoryStorageError.searchFailure("Memory search model not found at \(p)", code: "memory_search_model_missing",
                instruction: "Restore the missing model at the reported path; read Doctor to verify it.")
        case .modelNotLoaded(let r):
            return MemoryStorageError.searchFailure("Memory search model not loaded: \(r)", code: "memory_search_model_load_failed",
                instruction: "Read Doctor and repair the reported model load error.")
        case .invalidModelURL(let r):
            return MemoryStorageError.searchFailure("Invalid memory search model path: \(r)", code: "memory_search_model_path_invalid",
                instruction: "Correct the reported model path; read Doctor to verify it.")
        case .installedModelUnusable(let m, let r):
            return MemoryStorageError.searchFailure("Installed memory search model did not load (\(m)): \(r)", code: "memory_search_model_unusable",
                instruction: "Repair the installed model named in the error; read Doctor to verify it.")
        }
    }

    public var errorDescription: String? { MemoryV2Error.describe(failure) }
}
