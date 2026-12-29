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
        Teller or source of remembered words: \(MemoryRoot.nameForm), peer:<id>, or history:<session>/<id> for the user's exact whole message.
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
    static let personField = DoorFieldDescriptor.strings("person", """
        Only with verified, to link one person's several names, logins, handles, emails or numbers: list each exactly as in text and \
        say there what links them. One name needs no link; leave this out.
        """, maxItemLength: 80)
    static let tagsField = DoorFieldDescriptor.strings("tags", "Optional free-form tags.")
    static let confidenceField = DoorFieldDescriptor.number("confidence", "How confident this fact is true, 0..1. Default 0.8.")
    static let importanceField = DoorFieldDescriptor.number("importance", "How important this fact is to retain, 0..1. Default 0.5.")
    static let correctsField = DoorFieldDescriptor.thing("corrects", MemoryEntry.self, """
        Optional id of an existing memory this new fact corrects (e.g. from memory.recall). The old memory is marked \
        lifecycle=corrected with a lineage link to this one and drops out of recall and context. A correction or \
        instruction saved without a target can return possible_matches from recall. Supply an ID only if you judge \
        that the new wording explicitly replaces that memory.
        """)
    static let supersedesField = DoorFieldDescriptor.things("supersedes", MemoryEntry.self, "Optional memory ids this replaces; kept in history, excluded from recall.")
    static let correctionReasonField = DoorFieldDescriptor.string("correction_reason", """
        Optional one-line reason the old memory was wrong (stored on the corrected row's lineage).
        """)
    static let contextTopicsField = DoorFieldDescriptor.strings("context_topics", """
        A correction, instruction or preference names here when it applies: the situations, tasks, destinations or people \
        where it makes a difference, worded as a message or task about them would name them. Up to 8 phrases of at most 120 \
        characters, for correction, instruction, preference, note or an omitted kind; invalid scope is refused. Your own name and \
        the user's do nothing as a scope. A correction is brought in when a message, or the last exchange before it, names one of its \
        topics. A preference or instruction is brought in when they name two of its distinct topics or one \
        topic of more than one word: a single named word is not enough, so word each topic as specifically as its situation. Either \
        is brought into that turn without competing on similarity, a bounded few a turn: one that does not fit is held back and \
        mind.why says why. A message that only comes close to its words lets it compete like any memory. An agreement with no saved \
        topics comes to mind when a message comes close to its own words. Saving the same text can add occasions up to the \
        eight-topic cap. A save returns existing agreements with the supplied scope; nothing is retired without explicit supersedes or \
        corrects. Outside its scope it is not brought in automatically; explicit recall still finds it.
        """, maxItems: MemoryCommitArguments.topicLimit, maxItemLength: MemoryCommitArguments.topicCharacterLimit)
    static let doorFields = [
        textField, provenanceField, provenanceByField, sinceField, validFromField, validToField, rootsField, kindField, tagsField, confidenceField,
        importanceField, correctsField, supersedesField, correctionReasonField, contextTopicsField, personField,
    ]
    let text: String
    let provenance: String?
    let provenanceBy: String?
    let since: String?
    let validFrom: String?
    let validTo: String?
    let roots: [MemoryRootArguments]?
    let kind: String?
    let person: [String]?
    let tags: [String]?
    let confidence: Double?
    let importance: Double?
    let corrects: ThingGiven?
    let supersedes: [ThingGiven]?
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
        person = try door.strings(Self.personField)
        tags = try door.strings(Self.tagsField)
        confidence = try door.number(Self.confidenceField)
        importance = try door.number(Self.importanceField)
        corrects = try door.thing(Self.correctsField)
        supersedes = try door.things(Self.supersedesField)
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
