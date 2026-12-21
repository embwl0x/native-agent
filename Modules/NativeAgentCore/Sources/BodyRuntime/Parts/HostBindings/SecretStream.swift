import Foundation
// Blueprint: | `SecretStream.swift` | Preserve redaction and UTF-8 boundaries across transport chunks |

struct SecretStream: Sendable {
    private var held = Data()
    public init() {}

    mutating func pass(_ piece: Data, end: Bool, _ redactor: SecretRedactor) -> Data {
        let data = redactor.whole(held + piece)
        held = Data()
        guard !end else { return data }
        var hold = 0
        for secret in redactor.values {
            for count in (1..<max(secret.bytes.count, 1)) where count > hold && data.suffix(count) == secret.bytes.prefix(count) {
                hold = count
            }
        }
        held = Data(data.suffix(hold))
        return Data(data.dropLast(hold))
    }

    mutating func characters(_ piece: Data, end: Bool, _ redactor: SecretRedactor) -> Data {
        var data = pass(piece, end: end, redactor)
        if !end, let lead = data.suffix(4).lastIndex(where: { $0 & 0xC0 != 0x80 }), (0xC2...0xF4).contains(data[lead]) {
            let width = data[lead] >= 0xF0 ? 4 : data[lead] >= 0xE0 ? 3 : 2
            if data.endIndex - lead < width, String(data: data[..<lead], encoding: .utf8) != nil {
                held = data[lead...] + held
                data = data[..<lead]
            }
        }
        return data
    }
}
