import Foundation
// Blueprint: | `AgentJobProvenance.swift` | Job artifact provenance and its registration contract. |

public struct AgentJobProvenance: Sendable {
    public let contact: String
    public let peerID: String?
    public let job: String
    public let brief: String
    public var madeBy: String { "made by \(contact) for \(job)" }
}

public typealias AgentJobRegistrar = @Sendable (_ file: URL, _ provenance: AgentJobProvenance) throws -> (ref: String, version: Int)
