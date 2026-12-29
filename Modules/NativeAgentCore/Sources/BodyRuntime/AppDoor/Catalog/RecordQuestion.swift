import MacNerves
import PersistenceCore
import SenseCore
// Blueprint: | `RecordQuestion.swift` | The agent's live notebook and two historical reads, with their own filters and groupings |

enum RecordQuestion: String, CaseIterable {
    case experiences, details, notebook

    typealias Field = DoorActionArguments.Field
    private static let common: [Field] = [
        .optional("id", .any), .optional("kind"), .optional("status"), .optional("conversation", .thing(ConversationEntry.self)),
        .optional("since"), .optional("until"), .optional("limit", .integer), .optional("before", .any), .optional("skip", .integer)
    ]

    private static let subjects: [Field] = [.optional("action"), .optional("about"), .optional("subject"), .optional("subject_prefix"), .optional("source")]

    private var own: [Field] {
        switch self {
        case .notebook: []
        case .experiences: [.optional("id_prefix"), .optional("open_only", .boolean)]
        case .details: [.optional("message_id", .oneOrMany(SavedMessage.self)),
            .optional("did", .options(ActDid.allCases.map(\.rawValue)))]
        }
    }

    var facets: [ExperienceStore.Facet] {
        switch self {
        case .experiences: ExperienceStore.Facet.ofExperiences
        case .details: ExperienceStore.Facet.allCases
        case .notebook: []
        }
    }

    private var by: Field { .optional("by", .options(facets.map(\.rawValue))) }

    static let fields = [Field.optional("of", .options(allCases.map(\.rawValue))), RecordQuestion.details.by]
        + common + subjects + RecordQuestion.experiences.own + RecordQuestion.details.own

    var accepted: Set<String> {
        if self == .notebook { return ["of"] }
        return Set((Self.common + Self.subjects + own).flatMap(\.names)).union(["of", "by"])
    }

    private var implies: [String] {
        own.flatMap(\.names) + (self == .details ? Self.subjects.flatMap(\.names) : ["id"])
    }

    private static let detailGroups = ExperienceStore.Facet.allCases.filter { !ExperienceStore.Facet.shared.contains($0) }.map(\.rawValue)

    static func resolve(_ input: [String: JSONValue]) -> Self? {
        if let of = input["of"] { return of.stringValue.flatMap(Self.init(rawValue:)) }
        if case .int? = input["id"] { return .details }
        if experiences.implies.contains(where: { input[$0] != nil }) { return .experiences }
        if details.implies.contains(where: { input[$0] != nil }) || detailGroups.contains(input["by"]?.stringValue ?? "") { return .details }
        return nil
    }

    static let ways: [DoorActionArguments.Way] = allCases.map { grain in
        if grain == .notebook {
            return .init("", fixed: ["of": .string(grain.rawValue)], without: fields.dropFirst().flatMap(\.names))
        }
        var inferred = grain.implies.map { key in JSONValue.object(["required": .array([.string(key)])]) }
        if grain == .details {
            inferred.append(.object(["required": .array([.string("by")]), "properties": .object([
                "by": .object(["enum": .array(detailGroups.map(JSONValue.string))])])]))
        }
        return .init("", fixed: ["of": .string(grain.rawValue)], inferred: inferred)
    }

    static let guide = (allCases.map { grain -> String in
        if grain == .notebook { return "of:notebook (alone)" }
        return "of:" + grain.rawValue + " (" + ([grain.by] + grain.own).map(\.spelling).joined(separator: ", ") + ")"
    } + (common + subjects).map(\.spelling)).joined(separator: ", ")
}
