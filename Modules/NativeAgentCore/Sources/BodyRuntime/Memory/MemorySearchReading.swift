import MindCore
// Blueprint: | `MemorySearchReading.swift` | One memory search's checked reply, independent of later snapshot publication |

public struct MemorySearchReading: Sendable {
    public let query: String
    public let records: [MindCore.MemoryRecord]?
    public let issue: String?
}
