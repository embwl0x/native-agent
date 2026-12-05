import Foundation
// Blueprint: | `CognitiveWorkspaceSnapshot.swift` | Bounded workspace items, capsule mode and snapshot |

public enum CognitiveCapsuleMode: String, Sendable, Equatable, CaseIterable {
    case off
    case inspectOnly
    case inject
}
public struct CognitiveWorkspaceItem: Sendable, Equatable, Identifiable {
    public var id: UUID { node.id }
    public var node: CognitiveNode
    public var score: Double
    public var reasons: [String]

    public init(node: CognitiveNode, score: Double, reasons: [String]) {
        self.node = node
        self.score = (score).clamped01()
        self.reasons = reasons
    }
}

public struct CognitiveWorkspaceSnapshot: Sendable, Equatable {
    public var generatedAt: Date
    public var items: [CognitiveWorkspaceItem]
    public var inhibitedNodeIds: [UUID]

    public init(generatedAt: Date, items: [CognitiveWorkspaceItem], inhibitedNodeIds: [UUID] = []) {
        self.generatedAt = generatedAt
        self.items = items
        self.inhibitedNodeIds = inhibitedNodeIds
    }
}
