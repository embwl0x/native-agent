import Foundation
import PersistenceCore
// Blueprint: | `DeskLeft.swift` | What a round of an own thing left, read from its acts: something made, something found out or something the agent can now do, its words, the answer that left it, the place that opens it and when |

public struct DeskLeft: Sendable, Equatable {
    public enum Kind: String, Sendable { case made, found, can }

    package let kind: Kind
    package let words: String
    package var answer: String?
    package let thing: String?
    package internal(set) var at: String

    package init(_ kind: Kind, words: String, answer: String? = nil, thing: String? = nil, at: String = "") {
        self.kind = kind
        self.words = words
        self.answer = answer
        self.thing = thing
        self.at = at
    }

    init?(_ value: JSONValue) {
        guard let fields = value.objectValue, let kind = fields["kind"]?.stringValue.flatMap(Kind.init(rawValue:)),
              let words = fields["words"]?.stringValue, DeskJSON.optionalStringsAreValid(fields, keys: ["answer", "thing", "at"]) else { return nil }
        self.init(kind, words: words, answer: fields["answer"]?.nonblankString, thing: fields["thing"]?.stringValue, at: fields["at"]?.stringValue ?? "")
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = ["kind": .string(kind.rawValue), "words": .string(words)]
        DeskJSON.put(("answer", answer), ("thing", thing), ("at", at), in: &fields)
        return .object(fields)
    }
}
