import PersistenceCore
import MindCore
import DeskCore
import NativeAgentShared
// Blueprint: | `CommitMemoryArgs.swift` | Declared arguments for `CommitMemoryArgs` |

struct CommitMemoryArgs: DoorArgs {
    static let textField = DoorFieldDescriptor.string("text", """
        Nonblank fact/decision/preference: complete current decision and qualifications first, then incident history. Put \
        metadata in its fields, not a date/time/source/id/hash/'record of' preamble. Keep meaningful dates, e.g. deadlines or \
        when a rule takes effect.
        """, required: true)
    static let provenanceField = DoorFieldDescriptor.choice("provenance", MemoryRoot.How.stated.map(\.rawValue), """
        How you know this: told (someone told you — also set provenance_by), noticed (you noticed it yourself), \
        inferred (you worked it out), verified (you checked it yourself), remembered (my own past carried here — set \
        provenance_by to where it was kept).
        """)
    static let provenanceByField = DoorFieldDescriptor.string("provenance_by", """
        Who told you (told), e.g. \"Sam\", or where my own past was kept (remembered), e.g. \"my backup\" or the app name.
        Use \(MemoryRoot.nameForm), or the exact peer:<id> of an untrusted peer steering this ask.
        """)
    static let sinceField = DoorFieldDescriptor.string("since", """
        When you first knew this, as an ISO-8601 date-time such as 2026-10-20T00:16:38Z or a date; never after now. For my own past \
        carried from a backup or another app. Omit for what you learn now.
        """)
    static let validFromField = DoorFieldDescriptor.string("valid_from",
        "Local date word or ISO-8601 date-time when the fact becomes true. Omit if only the end is known.", format: "date-time")
    static let validToField = DoorFieldDescriptor.string("valid_to",
        "Local date word or ISO-8601 date-time when the fact stops being true. Omit for an open end.", format: "date-time")
    static let rootsField = DoorFieldDescriptor.objects("roots", MemoryRootArguments.self, description: """
        For peer reports, list one {how:"told", by:"peer:<id>"} per contribution, using peers steering this ask. Leave out since and the \
        top-level provenance fields.
        """)
    static let kindField = DoorFieldDescriptor.choice("kind", MemoryKindStamp.commitKinds, """
        What it is about. Correction is a standing correction; instruction is an agreement. Omit when none fits. Unsupported \
        supplied kinds are refused.
        """)
    static let tagsField = DoorFieldDescriptor.strings("tags", "Optional free-form tags.")
    static let confidenceField = DoorFieldDescriptor.number("confidence", "How confident this fact is true, 0..1. Default 0.8.")
    static let importanceField = DoorFieldDescriptor.number("importance", "How important this fact is to retain, 0..1. Default 0.5.")
    static let correctsField = DoorFieldDescriptor.string("corrects", """
        Optional id of an existing memory this new fact corrects (e.g. from memory.recall). The old memory is marked \
        lifecycle=corrected with a lineage link to this one and drops out of recall and context. A correction or \
        instruction saved without a target can return possible_matches from recall. Supply an ID only if you judge \
        that the new wording explicitly replaces that memory.
        """)
    static let supersedesField = DoorFieldDescriptor.strings("supersedes", "Optional memory ids this replaces; kept in history, excluded from recall.")
    static let correctionReasonField = DoorFieldDescriptor.string("correction_reason", """
        Optional one-line reason the old memory was wrong (stored on the corrected row's lineage).
        """)
    static let contextTopicsField = DoorFieldDescriptor.strings("context_topics", """
        For correction, instruction, preference, note or an omitted kind. Up to 8 explicit subject/scope phrases, each \
        non-empty and at most 120 characters. Every supplied entry is validated; invalid scope is refused. Use only the \
        agreement's stated scope. A save returns existing agreements with that same scope; nothing is retired without explicit \
        supersedes or corrects. Omit or use [] for global boundaries. This limits automatic injection, not explicit recall.
        """, maxItems: MemoryCommitArguments.topicLimit, maxItemLength: MemoryCommitArguments.topicCharacterLimit)
    static let doorFields = [
        textField, provenanceField, provenanceByField, sinceField, validFromField, validToField, rootsField, kindField, tagsField, confidenceField,
        importanceField, correctsField, supersedesField, correctionReasonField, contextTopicsField,
    ]
    let text: String
    let provenance: String?
    let provenanceBy: String?
    let since: String?
    let validFrom: String?
    let validTo: String?
    let roots: [MemoryRootArguments]?
    let kind: String?
    let tags: [String]?
    let confidence: Double?
    let importance: Double?
    let corrects: String?
    let supersedes: [String]?
    let correctionReason: String?
    let contextTopics: [String]?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        text = try door.requiredString(Self.textField)
        provenance = try door.string(Self.provenanceField)
        provenanceBy = try door.string(Self.provenanceByField)
        since = try door.string(Self.sinceField)
        validFrom = try door.string(Self.validFromField)
        validTo = try door.string(Self.validToField)
        roots = try door.objects(Self.rootsField, as: MemoryRootArguments.self)
        kind = try door.string(Self.kindField)
        tags = try door.strings(Self.tagsField)
        confidence = try door.number(Self.confidenceField)
        importance = try door.number(Self.importanceField)
        corrects = try door.string(Self.correctsField)
        supersedes = try door.strings(Self.supersedesField)
        correctionReason = try door.string(Self.correctionReasonField)
        contextTopics = try door.strings(Self.contextTopicsField)
    }

    var provenanceArguments: [String: JSONValue] {
        let rootValues = roots.map { roots in
            JSONValue.array(roots.map { root in
                .object(["how": .string(root.how), "by": root.by.map(JSONValue.string),
                         "since": root.since.map(JSONValue.string)].compactMapValues { $0 })
            })
        }
        return ["provenance": provenance.map(JSONValue.string), "provenance_by": provenanceBy.map(JSONValue.string),
                "since": since.map(JSONValue.string), "roots": rootValues].compactMapValues { $0 }
    }
}
