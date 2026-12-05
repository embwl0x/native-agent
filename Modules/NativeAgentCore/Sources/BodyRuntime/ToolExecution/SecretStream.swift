import Foundation
// Blueprint: | `SecretStream.swift` | Preserve redaction and UTF-8 boundaries across transport chunks |

/// Stream redaction holds secret prefixes of four or more bytes for the next piece. Up to three leading bytes may go out; their remainder is redacted.
struct SecretStream: Sendable {
    private var held = Data()
    /// Every 1-3 byte alignment of a secret's start already sent: a self-overlapping prefix (`-----BEGIN`) can align at several counts at once.
    private var begun: [(bytes: Data, count: Int)] = []
    public init() {}

    mutating func pass(_ piece: Data, end: Bool, _ redactor: SecretRedactor) -> Data {
        var data = held + piece
        held = Data()
        for (bytes, count) in begun.sorted(by: { $0.count < $1.count }) {
            let rest = bytes.dropFirst(count)
            if data.starts(with: rest), let name = redactor.values.first(where: { $0.bytes == bytes })?.name {
                data = Data("[secret:\(name)]".utf8) + data.dropFirst(rest.count)
            } else if !end, rest.starts(with: data) {
                held = data
                return Data()
            }
        }
        begun = []
        data = redactor.whole(data)
        guard !end else { return data }
        var hold = 0
        for secret in redactor.values {
            for count in (1..<max(secret.bytes.count, 1)) where data.suffix(count) == secret.bytes.prefix(count) {
                if count >= 4 { hold = max(hold, count) } else { begun.append((bytes: secret.bytes, count: count)) }
            }
        }
        if hold > 0 { begun = []; held = data.suffix(hold) }
        return data.dropLast(hold)
    }

    /// Hold incomplete UTF-8 across pieces without losing a secret prefix already partly shown; invalid bytes do not wait for impossible completion.
    mutating func characters(_ piece: Data, end: Bool, _ redactor: SecretRedactor) -> Data {
        var data = pass(piece, end: end, redactor)
        if !end, let lead = data.suffix(4).lastIndex(where: { $0 & 0xC0 != 0x80 }), (0xC2...0xF4).contains(data[lead]) {
            let width = data[lead] >= 0xF0 ? 4 : data[lead] >= 0xE0 ? 3 : 2
            if data.endIndex - lead < width, String(data: data[..<lead], encoding: .utf8) != nil {
                let moved = data.endIndex - lead
                begun = begun.compactMap { $0.count > moved ? (bytes: $0.bytes, count: $0.count - moved) : nil }
                held = data[lead...] + held
                data = data[..<lead]
            }
        }
        return data
    }
}
