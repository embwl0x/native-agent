import Foundation
import PersistenceCore
// Blueprint: | `ReadPageArgs.swift` | A fresh URL or another find on this turn’s HTTP receipt |

struct ReadPageArgs: DoorArgs {
    static let ways: [DoorActionArguments.Way] = [
        .init("", ["url"], without: ["source_id"], sample: ["find": .array([.string("price"), .string("shipping")])]),
        .init("", ["source_id", "find"], without: ["url", "full"])
    ]
    static let rootSchemaConstraints: [String: JSONValue] = ["anyOf": .array(ways.map(\.rule))]
    static let urlField = DoorFieldDescriptor.string("url", "Public HTTP(S).")
    static let sourceField = DoorFieldDescriptor.string("source_id", "HTTP source_receipt.source_id this turn.")
    static let findField = DoorFieldDescriptor("find", ActionDescriptor.stringOrStringArraySchema(
        "Paragraphs holding every word, eight per question plus context. With none, nearest gives the closest by meaning."), required: false)
    static let aroundField = DoorFieldDescriptor.int("paragraphs_around", "Context each side, default 1.", minimum: 0)
    static let afterField = DoorFieldDescriptor.int("after", "Prior next_after, for later hits.", minimum: 0)
    static let fullField = DoorFieldDescriptor.bool("full", "Whole extraction, paged. Overrides find.")
    static let rawField = DoorFieldDescriptor.bool("raw", "Skip the sense.")
    static let wrongField = DoorFieldDescriptor.bool("wrong", "Report a wrong view for raw text and repair guidance.")
    static let whyField = DoorFieldDescriptor.string("why", "Why it was wrong.")
    static let doorFields = [urlField, sourceField, findField, aroundField, afterField, fullField, rawField, wrongField, whyField]

    enum Source: Sendable {
        case url(String)
        case receipt(String)
    }

    let source: Source
    let find: DoorStringOrList?
    let around: Int?
    let after: Int?
    let full: Bool?
    let raw: Bool?
    let wrong: Bool?
    let why: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        let url = try door.string(Self.urlField)
        let id = try door.string(Self.sourceField)
        find = try door.stringOrList(Self.findField)
        around = try door.int(Self.aroundField)
        after = try door.int(Self.afterField)
        full = try door.bool(Self.fullField)
        raw = try door.bool(Self.rawField)
        wrong = try door.bool(Self.wrongField)
        why = try door.string(Self.whyField)
        switch (url, id) {
        case (let url?, nil): source = .url(url)
        case (nil, let id?) where find != nil && full == nil: source = .receipt(id)
        default: throw DoorDecodeError(path: door.path, accepted: DoorActionArguments.choices(Self.ways))
        }
        if let words = find?.values, words.isEmpty || words.contains(where: { $0.allSatisfy(\.isWhitespace) }) {
            throw DoorDecodeError(path: door.path + ".find", accepted: "words or a nonempty list of nonblank questions")
        }
    }

    var wire: [String: JSONValue] {
        var input: [String: JSONValue] = [:]
        switch source {
        case .url(let url): input[Self.urlField.name] = .string(url)
        case .receipt(let id): input[Self.sourceField.name] = .string(id)
        }
        input[Self.findField.name] = find?.wire
        input[Self.aroundField.name] = around.map { .int(Int64($0)) }
        input[Self.afterField.name] = after.map { .int(Int64($0)) }
        input[Self.fullField.name] = full.map(JSONValue.bool)
        input[Self.rawField.name] = raw.map(JSONValue.bool)
        input[Self.wrongField.name] = wrong.map(JSONValue.bool)
        input[Self.whyField.name] = why.map(JSONValue.string)
        return input
    }
}
