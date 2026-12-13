// Blueprint: | `SenseMemoryProvenanceSink.swift` | Port for carrying sense provenance into memory |

public protocol SenseMemoryProvenanceSink: Sendable {
    func markVersionWrong(senseID: String, version: Int) async throws
}
