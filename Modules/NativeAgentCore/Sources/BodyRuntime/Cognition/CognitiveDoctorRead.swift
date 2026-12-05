import MindCore
// Blueprint: | `CognitiveDoctorRead.swift` | Hold checked cognitive Doctor evidence |

public struct CognitiveDoctorRead: Sendable {
    public let configuration: CognitiveConfiguration
    public let affect: CognitiveAffectState
    public let substrate: CognitiveSubstrateSnapshot
    public let workspace: CognitiveWorkspaceSnapshot
    public let associations: [CognitiveAssociationEdge]
    public let associationMissingEndpointCount: Int
    public let receiptRead: CognitiveReceiptRead
    public let organism: OrganismSnapshot
}
