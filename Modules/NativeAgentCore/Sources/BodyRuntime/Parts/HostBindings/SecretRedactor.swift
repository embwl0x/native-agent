import Foundation
import PersistenceCore
// Blueprint: | `SecretRedactor.swift` | Insert and redact known secret forms in complete values |

func insertingSecrets(_ text: String, _ values: [String: String], url: Bool = false) -> String {
    values.reduce(text) { text, entry in
        text.replacingOccurrences(of: "{{secret:\(entry.key)}}",
            with: url ? entry.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? entry.value
                : entry.value)
    }
}

struct SecretRedactor: Sendable {
    private(set) var values: [(name: String, bytes: Data)] = []
    init() {}

    mutating func add(_ values: [String: String]) {
        for (name, value) in values {
            let quoted = (try? JSONValue.string(value).serializedData(pretty: false)).map { String(decoding: $0.dropFirst().dropLast(), as: UTF8.self) }
                ?? value
            let utf8 = value.unicodeScalars.map { scalar -> String in
                switch scalar {
                case "\"": "\\\""
                case "\\": "\\\\"
                case "\n": "\\n"
                case "\r": "\\r"
                case "\t": "\\t"
                case _ where scalar.value < 0x20: unsafe String(format: "\\u%04x", scalar.value)
                default: String(scalar)
                }
            }.joined()
            let forms = [value, value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? value,
                         quoted, quoted.replacingOccurrences(of: "/", with: "\\/"), quoted.replacingOccurrences(of: "\\/", with: "/"), utf8,
                         Data(value.utf8).base64EncodedString()]
            for form in Set(forms) where !self.values.contains(where: { $0.bytes == Data(form.utf8) }) {
                self.values.append((name, Data(form.utf8)))
            }
        }
    }

    func callAsFunction(_ text: String) -> String {
        values.reduce(text) { $0.replacingOccurrences(of: String(decoding: $1.bytes, as: UTF8.self), with: "[secret:\($1.name)]") }
    }

    func name(_ text: String) -> String {
        values.reduce(text.lowercased()) { $0.replacingOccurrences(of: String(decoding: $1.bytes, as: UTF8.self).lowercased(), with: "[secret:\($1.name)]") }
    }

    func whole(_ data: Data) -> Data {
        values.reduce(data) { data, secret in
            var out = Data(), rest = data[...]
            while let found = rest.range(of: secret.bytes) {
                out += rest[..<found.lowerBound] + Data("[secret:\(secret.name)]".utf8); rest = rest[found.upperBound...]
            }
            return out + rest
        }
    }
}
