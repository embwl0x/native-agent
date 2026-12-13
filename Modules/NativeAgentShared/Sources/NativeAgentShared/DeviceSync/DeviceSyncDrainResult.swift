// Blueprint: | `DeviceSyncDrainResult.swift` | Checked device-sync receive outcome |

public enum DeviceSyncDrainResult: Sendable {
    case success(Int)
    case failure(DeviceSyncError, dispatched: Int = 0)
    case skipped(Int)

    public var dispatchedCount: Int {
        switch self {
        case .success(let count), .skipped(let count), .failure(_, let count): return count
        }
    }
}
