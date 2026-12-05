import MindCore
// Blueprint: | `CognitiveObservatoryDetail.swift` | Hold a detailed observatory snapshot |

public struct CognitiveObservatoryDetail: Sendable {
    public var configuration: CognitiveConfiguration
    public var summary: CognitiveObservatorySnapshot
    public var substrate: CognitiveSubstrateSnapshot
    public var workspace: CognitiveWorkspaceSnapshot
    public var associations: [CognitiveAssociationEdge]
    public var schemaProposals: [CognitiveSchemaProposal]
    public var developmentalTimeline: [CognitiveDevelopmentalTimelineEvent]
    public var growthWeek: CognitiveGrowthWeek
    public var reflections: [CognitiveReflectionReceipt]
    public var receiptRead: CognitiveReceiptRead
    public var organism: OrganismSnapshot
    public var capsulePreview: CognitiveCapsule?
    public var capsulePreviewInfo: CapsulePreviewInfo?
}
