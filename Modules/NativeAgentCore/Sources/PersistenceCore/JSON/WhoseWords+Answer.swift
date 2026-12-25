import Foundation
import NativeAgentCore
// Blueprint: | `WhoseWords+Answer.swift` | Read an answer by its declaration: the label its words carry with who and where, the words themselves, and the labels a saved record already holds |

extension WhoseWords {
    package func label(input: [String: JSONValue], answer: JSONValue) -> String? {
        switch self {
        case .own: return nil
        case .output: return Self.command
        case .others(let kind, let keys):
            let place = keys.lazy.compactMap { input[$0]?.nonemptyString ?? Self.first($0, in: answer, depth: 3) }.first
            return place.map { Self.named(kind, $0) } ?? kind
        }
    }

    package func command(in input: [String: JSONValue]) -> String? {
        guard case .output(let keys) = self, let given = keys.lazy.compactMap({ input[$0] }).first else { return nil }
        return given.stringValue ?? given.arrayValue.map { $0.compactMap(\.stringValue).joined(separator: " ") }
    }

    package static func recorded(in value: JSONValue, depth: Int = 8) -> [String]? {
        guard depth > 0 else { return nil }
        let found: [[String]] = switch value {
        case .object(let fields):
            fields.keys.sorted().compactMap { name in
                fields[name].flatMap { name == key ? labels($0) : recorded(in: $0, depth: depth - 1) }
            }
        case .array(let items): items.compactMap { recorded(in: $0, depth: depth - 1) }
        default: []
        }
        return found.isEmpty ? nil : found.flatMap(\.self)
    }

    package static func labels(_ value: JSONValue?) -> [String] {
        let given = value?.stringValue.map { [$0] } ?? value?.arrayValue?.compactMap(\.stringValue) ?? []
        return given.map { $0 == notRecorded ? unnamed : line($0) }.filter { !$0.isEmpty }
    }

    package static func text(in answer: JSONValue, besides input: [String: JSONValue] = [:]) -> String {
        var given: Set<String> = [], found: [String] = []
        func walk(_ value: JSONValue, _ take: (String) -> Void) {
            switch value {
            case .string(let text): take(text)
            case .array(let items): items.forEach { walk($0, take) }
            case .object(let fields): fields.keys.sorted().forEach { name in fields[name].map { walk($0, take) } }
            default: break
            }
        }
        walk(.object(input)) { given.insert($0) }
        walk(answer) { if $0.count > 3, !given.contains($0) { found.append($0) } }
        return found.joined(separator: "\n")
    }

    private static func first(_ key: String, in value: JSONValue, depth: Int) -> String? {
        guard depth > 0, case .object(let fields) = value else { return nil }
        if let found = fields[key]?.nonemptyString { return found }
        for name in fields.keys.sorted() {
            if let nested = fields[name], let found = first(key, in: nested, depth: depth - 1) { return found }
        }
        return nil
    }
}
