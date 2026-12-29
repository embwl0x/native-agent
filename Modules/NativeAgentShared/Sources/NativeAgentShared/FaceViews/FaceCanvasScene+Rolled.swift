import Foundation
// Blueprint: | `FaceCanvasScene+Rolled.swift` | A changed number in a canvas text as it rolls from its old figure to its new one, its decimals, grouping and sign kept; words that changed any other way do not roll |

extension FaceCanvasScene {
    static func rolled(_ old: String, _ new: String, _ t: Double) -> String? {
        let a = Array(old), b = Array(new)
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        func numeric(_ character: Character) -> Bool { character.isASCII && (character.isNumber || character == "," || character == ".") }
        while head > 0, numeric(a[head - 1]) { head -= 1 }
        while tail > 0, numeric(a[a.count - tail]) { tail -= 1 }
        if head > 0, a[head - 1] == "-", head == 1 || !(a[head - 2].isLetter || a[head - 2].isNumber) { head -= 1 }
        guard let from = Figure(String(a[head..<(a.count - tail)])), let to = Figure(String(b[head..<(b.count - tail)])) else { return nil }
        return String(a[..<head]) + to.words(for: from.value + (to.value - from.value) * t) + String(a[(a.count - tail)...])
    }

    private struct Figure {
        let value: Double
        let decimals: Int
        let grouped: Bool

        init?(_ words: String) {
            let unsigned = words.hasPrefix("-") ? String(words.dropFirst()) : words
            let parts = unsigned.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), let whole = parts.first, whole.first?.isNumber == true,
                  whole.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ",") }),
                  parts.count == 1 || (!parts[1].isEmpty && parts[1].allSatisfy { $0.isASCII && $0.isNumber }),
                  let value = Double(unsigned.replacingOccurrences(of: ",", with: "")) else { return nil }
            self.value = words.hasPrefix("-") ? -value : value
            decimals = parts.count == 2 ? parts[1].count : 0
            grouped = whole.contains(",")
        }

        func words(for value: Double) -> String {
            let fixed = unsafe String(format: "%.\(decimals)f", abs(value))
            let parts = fixed.split(separator: ".", omittingEmptySubsequences: false)
            var whole = String(parts[0])
            if grouped {
                var digits = Array(whole)
                var index = digits.count - 3
                while index > 0 { digits.insert(",", at: index); index -= 3 }
                whole = String(digits)
            }
            let negative = value < 0 && fixed.contains(where: { $0.isNumber && $0 != "0" })
            return (negative ? "-" : "") + whole + (parts.count == 2 ? "." + parts[1] : "")
        }
    }
}
