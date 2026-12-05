import Foundation
// Blueprint: | `ContextGenerationDraft.swift` | Context generation draft and committed generation record |

public struct ContextGenerationDraft: Codable, Equatable, Sendable {
    public let reason: String
    public let changedSources: [ContextCompiledSource]
    public let removedSourceIDs: Set<ContextSourceID>
    public let createdAt: Date

    public init(
        reason: String,
        changedSources: [ContextCompiledSource],
        removedSourceIDs: Set<ContextSourceID> = [],
        createdAt: Date = Date()
    ) {
        self.reason = reason
        self.changedSources = changedSources
        self.removedSourceIDs = removedSourceIDs
        self.createdAt = createdAt
    }
}


public struct ContextGenerationRecord: Codable, Equatable, Sendable {
    public let id: Int64
    public let parentID: Int64?
    public let createdAt: Date
    public let reason: String
    public let sourceFingerprint: String
    public let atomCount: Int
    public let sourceCount: Int

    public init(
        id: Int64,
        parentID: Int64?,
        createdAt: Date,
        reason: String,
        sourceFingerprint: String,
        atomCount: Int,
        sourceCount: Int
    ) {
        self.id = id
        self.parentID = parentID
        self.createdAt = createdAt
        self.reason = reason
        self.sourceFingerprint = sourceFingerprint
        self.atomCount = atomCount
        self.sourceCount = sourceCount
    }
}
