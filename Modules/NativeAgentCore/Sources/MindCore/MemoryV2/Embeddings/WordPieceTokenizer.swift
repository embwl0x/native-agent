import Foundation

// Blueprint: | `WordPieceTokenizer.swift` | `WordPieceTokenizer`: bge BERT vocabulary tokenization, greedy subwords, encoded token IDs and the passages a text longer than the model sees is read in |

public final class WordPieceTokenizer: Sendable {
    public let vocab: [String: Int]
    private let unkID: Int
    private let clsID: Int
    private let sepID: Int
    private let padID: Int

    public init(vocabURL: URL) throws {
        let raw = try String(contentsOf: vocabURL, encoding: .utf8)
        var dict: [String: Int] = [:]
        var idx = 0
        for line in raw.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let tok = String(line).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if tok.isEmpty { continue }
            guard Int32(exactly: idx) != nil else {
                throw EmbeddingError.modelNotLoaded(reason: "WordPiece vocabulary ID exceeds Int32 range")
            }
            if dict[tok] == nil {
                dict[tok] = idx
            }
            let (next, overflow) = idx.addingReportingOverflow(1)
            guard !overflow else { throw EmbeddingError.modelNotLoaded(reason: "WordPiece vocabulary is too large") }
            idx = next
        }
        guard let unk = dict["[UNK]"], let cls = dict["[CLS]"],
              let sep = dict["[SEP]"], let pad = dict["[PAD]"] else {
            throw EmbeddingError.modelNotLoaded(reason: "WordPiece vocabulary lacks required [UNK], [CLS], [SEP] or [PAD] token")
        }
        self.unkID = unk
        self.clsID = cls
        self.sepID = sep
        self.padID = pad
        self.vocab = dict
    }

    public func encode(_ text: String, maxLength: Int) -> (inputIds: [Int], attentionMask: [Int]) {
        let maxLength = max(0, maxLength)
        let bodyMax = max(0, maxLength - 2)
        let ids = pieces(text, upTo: bodyMax + 1)
        var inputIds: [Int] = [clsID] + ids.prefix(bodyMax) + [sepID]
        var mask = [Int](repeating: 1, count: inputIds.count)
        while inputIds.count < maxLength {
            inputIds.append(padID)
            mask.append(0)
        }
        if inputIds.count > maxLength {
            inputIds = Array(inputIds.prefix(maxLength))
            mask = Array(mask.prefix(maxLength))
        }
        return (inputIds, mask)
    }

    func length(of text: String, maxLength: Int) -> Int { pieces(text, upTo: maxLength).count }

    func passages(of text: String, maxLength: Int) -> [Range<String.Index>]? {
        let window = max(1, maxLength - 2), room = max(1, window / 2)
        guard text.utf8.count > window, pieces(text, upTo: window + 1).count > window else { return [] }
        var parts: [(range: Range<String.Index>, count: Int)] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.bySentences, .substringNotRequired]) { _, sentence, _, _ in
            let count = self.pieces(String(text[sentence]), upTo: window + 1).count
            guard count > window else {
                if count > 0 { parts.append((sentence, count)) }
                return
            }
            var from = sentence.lowerBound, held = 0
            text.enumerateSubstrings(in: sentence, options: [.byWords, .substringNotRequired]) { _, _, word, _ in
                let size = self.pieces(String(text[word]), upTo: window).count
                if held + size > window, from < word.lowerBound {
                    parts.append((from..<word.lowerBound, held))
                    from = word.lowerBound
                    held = 0
                }
                held += size
            }
            if held > 0, from < sentence.upperBound { parts.append((from..<sentence.upperBound, held)) }
        }
        var passages: [(range: Range<String.Index>, count: Int)] = []
        for part in parts {
            if let last = passages.last, last.count + part.count <= room {
                passages[passages.count - 1] = (last.range.lowerBound..<part.range.upperBound, last.count + part.count)
            } else {
                passages.append(part)
            }
        }
        return passages.isEmpty ? nil : passages.map(\.range)
    }

    private func pieces(_ text: String, upTo limit: Int) -> [Int] {
        var s = String(String.UnicodeScalarView(text.unicodeScalars.compactMap { scalar in
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { return UnicodeScalar(0x20) }
            if scalar.value == 0 || scalar.value == 0xFFFD { return nil }
            switch scalar.properties.generalCategory {
            case .control, .format, .privateUse, .surrogate, .unassigned: return nil
            default: return scalar
            }
        })).lowercased()
        s = (s as NSString).precomposedStringWithCanonicalMapping
        s = String(String.UnicodeScalarView(s.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
            $0.properties.generalCategory != .nonspacingMark
        }))

        var ids: [Int] = []
        func appendWord(_ word: String) {
            guard !word.isEmpty else { return }
            let pieces = word.unicodeScalars.count > 100 ? [unkID] : wordpieceGreedy(word)
            ids.append(contentsOf: pieces.prefix(max(0, limit - ids.count)))
        }
        var word = ""
        for scalar in s.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || isPunctuation(scalar) || isChineseCharacter(scalar) {
                appendWord(word)
                word = ""
                if ids.count >= limit { break }
                if !CharacterSet.whitespacesAndNewlines.contains(scalar) { appendWord(String(scalar)) }
                if ids.count >= limit { break }
            } else {
                word.unicodeScalars.append(scalar)
            }
        }
        if ids.count < limit { appendWord(word) }
        return ids
    }

    private func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if (v >= 33 && v <= 47) || (v >= 58 && v <= 64) || (v >= 91 && v <= 96) || (v >= 123 && v <= 126) {
            return true
        }
        return CharacterSet.punctuationCharacters.contains(scalar)
    }

    private func isChineseCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF,
             0x2A700...0x2B73F, 0x2B740...0x2B81F, 0x2B820...0x2CEAF,
             0xF900...0xFAFF, 0x2F800...0x2FA1F:
            return true
        default:
            return false
        }
    }

    private func wordpieceGreedy(_ word: String) -> [Int] {
        let chars = Array(word.unicodeScalars)
        var subTokens: [Int] = []
        var start = 0
        while start < chars.count {
            var end = chars.count
            var match: Int? = nil
            while start < end {
                var piece = String(String.UnicodeScalarView(chars[start..<end]))
                if start > 0 { piece = "##" + piece }
                if let id = vocab[piece] {
                    match = id
                    break
                }
                end -= 1
            }
            guard let m = match else {
                return [unkID]
            }
            subTokens.append(m)
            start = end
        }
        return subTokens
    }
}
