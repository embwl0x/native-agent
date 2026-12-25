import Foundation
// Blueprint: | `WholeWords.swift` | Where a text says a name whole: any case, never inside a longer word |

extension String {
    public func ranges(naming name: String) -> [Range<Index>] {
        guard !name.isEmpty else { return [] }
        var found: [Range<Index>] = [], start = startIndex
        while let match = range(of: name, options: .caseInsensitive, range: start..<endIndex) {
            let before = match.lowerBound == startIndex ? nil : self[index(before: match.lowerBound)]
            let after = match.upperBound == endIndex ? nil : self[match.upperBound]
            if ![before, after].compactMap(\.self).contains(where: { $0.isLetter || $0.isNumber }) { found.append(match) }
            start = match.upperBound
        }
        return found
    }
}
