import Synchronization
import Foundation
// Blueprint: | `SenseEntryProgress.swift` | First-entry progress state and observation |

/// Share progress admission between supervisor and watchdog; only successful reads and valid publish/notify may advance it.
public struct SenseEntryProgress: Sendable {
    private var readAddresses: Set<String?> = []
    private var highWater: Double?

    public init() {}

    public mutating func read(address: String?) -> Bool {
        readAddresses.insert(address).inserted
    }

    /// Nil reports a completed unit; repeated marks cannot renew progress.
    public mutating func advance(to value: Double?) throws -> Double? {
        let n = value ?? (highWater ?? 0) + 1
        guard n.isFinite else {
            throw SenseFailure(code: "bad_output", message: "Sense progress requires a finite number.")
        }
        guard highWater == nil || n > highWater! else { return nil }
        highWater = n
        return n
    }
}
