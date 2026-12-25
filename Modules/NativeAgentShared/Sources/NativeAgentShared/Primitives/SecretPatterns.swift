import Foundation

// Blueprint: | `SecretPatterns.swift` | `SecretPatterns`: credential patterns, each with the literal signs no match can be without; one pass over a text's bytes finds every sign it holds, and only the patterns whose signs are all there are run. |

public struct SecretPatterns: Sendable {
    public struct Pattern: Sendable {
        public let kind: String
        public let expression: NSRegularExpression
        let signs: [[String]]

        public init(_ kind: String, _ pattern: String, signs: [[String]], options: NSRegularExpression.Options = .caseInsensitive) {
            do { expression = try NSRegularExpression(pattern: pattern, options: options) }
            catch { preconditionFailure("Secret pattern \(kind) failed: \(error)") }
            self.kind = kind
            self.signs = signs
        }
    }

    private let patterns: [Pattern]
    private let needs: [[UInt128]]
    private let signs: [[UInt8]]
    private let first: [UInt128]
    private let second: [UInt128]

    public init(_ patterns: [Pattern]) {
        var signs: [[UInt8]] = []
        var needs: [[UInt128]] = []
        for pattern in patterns {
            var groups: [UInt128] = []
            for group in pattern.signs {
                var mask: UInt128 = 0
                for sign in group {
                    let bytes = Array(sign.utf8)
                    let at = signs.firstIndex(of: bytes) ?? signs.count
                    if at == signs.count { signs.append(bytes) }
                    precondition(at < UInt128.bitWidth && !bytes.isEmpty && bytes == bytes.map(Self.lower) && bytes.allSatisfy { $0 < 0x80 },
                                 "\(sign) can't be a sign of \(pattern.kind)")
                    mask |= Self.bit(at)
                }
                groups.append(mask)
            }
            needs.append(groups)
        }
        var first = [UInt128](repeating: 0, count: 256), second = [UInt128](repeating: 0, count: 257)
        for (at, sign) in signs.enumerated() {
            for byte in UInt8.min...UInt8.max {
                if Self.lower(byte) == sign[0] { first[Int(byte)] |= Self.bit(at) }
                if sign.count == 1 || Self.lower(byte) == sign[1] { second[Int(byte)] |= Self.bit(at) }
            }
            if sign.count == 1 { second[256] |= Self.bit(at) }
        }
        self.patterns = patterns
        self.needs = needs
        self.signs = signs
        self.first = first
        self.second = second
    }

    public func matches(_ value: String) -> Bool {
        let held = signsHeld(in: value)
        let range = NSRange(location: 0, length: (value as NSString).length)
        return zip(patterns, needs).contains { pattern, needs in
            needs.allSatisfy { $0 & held != 0 } && pattern.expression.firstMatch(in: value, range: range) != nil
        }
    }

    func rewriting(_ value: String, _ rewrite: (Pattern, String) -> String?) -> String {
        var text = value, held = signsHeld(in: value)
        for (pattern, needs) in zip(patterns, needs) where needs.allSatisfy({ $0 & held != 0 }) {
            guard let rewritten = rewrite(pattern, text) else { continue }
            text = rewritten
            held = signsHeld(in: text)
        }
        return text
    }

    private func signsHeld(in text: String) -> UInt128 {
        let utf8 = text.utf8
        let bytes = utf8.span
        var held: UInt128 = 0
        for at in 0..<bytes.count {
            let byte = bytes[at]
            if byte >= 0xC3, Self.foldsToASCII(bytes, at) { return .max }
            var rest = first[Int(byte)] & second[at + 1 < bytes.count ? Int(bytes[at + 1]) : 256] & ~held
            while rest != 0 {
                let sign = rest.trailingZeroBitCount
                rest &= rest - 1
                if Self.stands(signs[sign], in: bytes, at: at) { held |= Self.bit(sign) }
            }
        }
        return held
    }

    private static func stands(_ sign: [UInt8], in bytes: Span<UInt8>, at: Int) -> Bool {
        guard at + sign.count <= bytes.count else { return false }
        for offset in sign.indices where lower(bytes[at + offset]) != sign[offset] { return false }
        return true
    }

    private static func foldsToASCII(_ bytes: Span<UInt8>, _ at: Int) -> Bool {
        switch bytes[at] {
        case 0xC3: bytes[at + 1] == 0x9F
        case 0xC5: bytes[at + 1] == 0xBF
        case 0xE1: bytes[at + 1] == 0xBA && bytes[at + 2] == 0x9E
        case 0xE2: bytes[at + 1] == 0x84 && bytes[at + 2] == 0xAA
        case 0xEF: bytes[at + 1] == 0xAC && bytes[at + 2] <= 0x86
        default: false
        }
    }

    private static func lower(_ byte: UInt8) -> UInt8 { (0x41...0x5A).contains(byte) ? byte + 0x20 : byte }

    private static func bit(_ at: Int) -> UInt128 { 1 << UInt128(at) }
}
