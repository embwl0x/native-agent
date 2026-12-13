import Foundation
// Blueprint: | `PageActRequest.swift` | Page control, submitted values and operation identity |

public struct PageActRequest: Codable, Sendable, Equatable {
    public var page: String
    public var row: String
    public var action: String
    public var value: PartFace.Value?
    public var expectedRevision: String?
    public var expectedPageRevision: String?
    public var expectedCall: PartFace.Call?
    public var answers: Bool?
    public var operation: UUID?
    public var undoOf: UUID?
    public var checking: Bool?
    public init(page: String, row: String, action: String, value: PartFace.Value?, expectedRevision: String?, expectedCall: PartFace.Call?,
                answers: Bool? = nil, operation: UUID? = nil, undoOf: UUID? = nil, checking: Bool? = nil,
                expectedPageRevision: String? = nil) {
        self.page = page
        self.row = row
        self.action = action
        self.value = value
        self.expectedRevision = expectedRevision
        self.expectedPageRevision = expectedPageRevision
        self.expectedCall = expectedCall
        self.answers = answers
        self.operation = operation
        self.undoOf = undoOf
        self.checking = checking
    }
}
