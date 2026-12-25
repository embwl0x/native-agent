import NativeAgentCore
// Blueprint: | `JSONValue+Difference.swift` | The first place two JSON values part, in words |

extension JSONValue {
    package static func firstDifference(expected: JSONValue, returned: JSONValue, path: String = "returned") -> String? {
        guard expected != returned else { return nil }
        switch (expected, returned) {
        case (.object(let wanted), .object(let given)):
            for key in Set(wanted.keys).union(given.keys).sorted() where wanted[key] != given[key] {
                let place = path + "." + key
                guard let want = wanted[key] else { return "\(place) was returned and not expected" }
                guard let got = given[key] else { return "\(place) is missing" }
                return firstDifference(expected: want, returned: got, path: place)
            }
            return nil
        case (.array(let wanted), .array(let given)):
            for (index, pair) in zip(wanted, given).enumerated() where pair.0 != pair.1 {
                return firstDifference(expected: pair.0, returned: pair.1, path: path + "[\(index)]")
            }
            return "\(path) has \(given.count) items, not \(wanted.count)"
        default:
            func shown(_ value: JSONValue) -> String {
                let text = ContextSecretContentPolicy.redactedFragment((try? value.serialize(pretty: false)) ?? "an unreadable value")
                return text.count <= 120 ? text : String(text.prefix(119)) + "…"
            }
            return "\(path) is \(shown(returned)), not \(shown(expected))"
        }
    }
}
