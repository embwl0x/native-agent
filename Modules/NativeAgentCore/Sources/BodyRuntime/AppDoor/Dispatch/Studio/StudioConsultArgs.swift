import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `StudioConsultArgs.swift` | Declared arguments for `StudioConsultArgs` |

struct StudioConsultArgs: DoorArgs {
    static let artifactRefsField = DoorFieldDescriptor("artifact_refs", ActionDescriptor.stringArraySchema("""
        File paths or URLs to the actual work being asked about. Omit or leave empty only for a description-only consult.
        """), required: false)
    static let descriptionField = DoorFieldDescriptor.string("description", "What the work is, in words. Required when there are no artifact_refs.")
    static let portionAvailableField = DoorFieldDescriptor.string("portion_available", """
        What portion is actually available — the whole thing, one spread, a rough cut, a single screen.
        """)
    static let questionField = DoorFieldDescriptor.string("question", "The real question being asked. Required.", required: true)
    static let projectContextField = DoorFieldDescriptor.string("project_context", "What the work is for and who it is for.")
    static let stageField = DoorFieldDescriptor.string("stage", "Where the work is — sketch, draft, near-final, shipped.")
    static let constraintsField = DoorFieldDescriptor.string("constraints", "Real constraints: budget, format, deadline, brand, technical limits.")
    static let priorDiscussionField = DoorFieldDescriptor.string("prior_discussion", "What has already been argued about this, if anything.")
    static let descriptionOnlyField = DoorFieldDescriptor("description_only", ToolSchema.boolSchema("""
        True when no actual work is attached — a concept or brief only. must be true when artifact_refs is empty; such a \
        consult can never become a journal encounter.
        """), required: false)
    static let doorFields = [
        artifactRefsField, descriptionField, portionAvailableField, questionField,
        projectContextField, stageField, constraintsField, priorDiscussionField,
        descriptionOnlyField
    ]

    let artifactRefs: [String]?
    let description: String?
    let portionAvailable: String?
    let question: String
    let projectContext: String?
    let stage: String?
    let constraints: String?
    let priorDiscussion: String?
    let descriptionOnly: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        artifactRefs = try door.strings(Self.artifactRefsField)
        description = try door.string(Self.descriptionField)
        portionAvailable = try door.string(Self.portionAvailableField)
        question = try door.string(Self.questionField)!
        projectContext = try door.string(Self.projectContextField)
        stage = try door.string(Self.stageField)
        constraints = try door.string(Self.constraintsField)
        priorDiscussion = try door.string(Self.priorDiscussionField)
        descriptionOnly = try door.bool(Self.descriptionOnlyField)
    }
}
