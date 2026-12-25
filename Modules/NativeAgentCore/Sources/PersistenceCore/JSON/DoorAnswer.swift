import Foundation
// Blueprint: | `DoorAnswer.swift` | `DoorAnswer`: the struct that writes an action's answer is the form it declares, snake_case, a missing field left out; `DoorThing`: a kind the agent handles in more than one action; `Either`: an action whose arguments decide which of two answers it gives |

public protocol DoorAnswer: Codable, Sendable {}

public protocol DoorThing: DoorAnswer {
    static var kind: String { get }
    static var identity: String { get }
    static var seen: [String] { get }
    static var beside: [String: [String]] { get }
}

extension DoorThing {
    public static var identity: String { "id" }
    public static var seen: [String] { [] }
    public static var beside: [String: [String]] { [:] }
}

public enum Either<One: DoorAnswer, Other: DoorAnswer>: DoorAnswer {
    case one(One), other(Other)

    public init(from decoder: any Decoder) throws {
        do { self = .one(try One(from: decoder)) } catch { self = .other(try Other(from: decoder)) }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .one(let answer): try answer.encode(to: encoder)
        case .other(let answer): try answer.encode(to: encoder)
        }
    }
}

extension DoorAnswer {
    public func fields() throws -> [String: JSONValue] {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .custom { path in AnswerName(path.last?.stringValue ?? "") }
        return try JSONValue.parse(encoder.encode(self)).objectValue ?? [:]
    }

    public func answer(status: String? = "completed", _ receipt: [String: JSONValue] = [:]) throws -> JSONValue {
        var told = try fields().merging(receipt) { own, _ in own }
        if let status, told["status"] == nil { told["status"] = .string(status) }
        return .object(told)
    }
}

package struct AnswerName: CodingKey {
    package let stringValue: String
    package var intValue: Int? { nil }
    package init?(intValue: Int) { nil }
    package init(stringValue: String) { self.stringValue = stringValue }

    package init(_ name: String) {
        let letters = Array(name)
        var written = ""
        for (index, letter) in letters.enumerated() {
            if letter.isUppercase, index > 0, letters[index - 1] != "_",
               !letters[index - 1].isUppercase || (index + 1 < letters.count && letters[index + 1].isLowercase) {
                written.append("_")
            }
            written += letter.lowercased()
        }
        stringValue = written
    }
}

public struct ReceiptAnswer: DoorAnswer {
    public init() {}
}

public struct OpenAnswer: DoorAnswer {
    public init() {}
}
