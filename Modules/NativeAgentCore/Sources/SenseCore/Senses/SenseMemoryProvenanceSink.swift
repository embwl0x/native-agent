// Blueprint: | `SenseMemoryProvenanceSink.swift` | Port for carrying sense provenance into memory |

/// MemoryV2 owns durable flags; lifecycle and door reporting must identify the exact version.
public protocol SenseMemoryProvenanceSink: Sendable {
    func markVersionWrong(senseID: String, version: Int) async throws
}
