import Foundation
import Darwin
// Blueprint: | `FileLockError.swift` | Report checked file lock sidecar failures |

public enum FileLockError: LocalizedError, CustomNSError {
    case busy(path: String)
    case sidecarReplaced(path: String)
    case notRegularFile(path: String)
    case posix(operation: String, path: String, code: Int32)
    case cancelled

    public static let errorDomain = "FileLock"

    public var errorCode: Int {
        switch self {
        case .busy: Int(ETIMEDOUT)
        case .sidecarReplaced: Int(EAGAIN)
        case .notRegularFile: Int(EINVAL)
        case .posix(_, _, let code): Int(code)
        case .cancelled: Int(ECANCELED)
        }
    }

    public var errorDescription: String? {
        switch self {
        case .busy(let path): "Lock at \(path) is busy."
        case .sidecarReplaced(let path): "Lock file at \(path) changed during acquisition. Repair the owner replacing it."
        case .notRegularFile(let path): "Lock at \(path) is not a regular file."
        case .posix(let operation, let path, let code): "\(operation) failed at \(path): \(unsafe String(cString: strerror(code)))"
        case .cancelled: "The file lock wait was cancelled."
        }
    }
}
