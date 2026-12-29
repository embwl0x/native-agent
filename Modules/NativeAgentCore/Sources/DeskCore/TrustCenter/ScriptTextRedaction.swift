import Foundation
// Blueprint: | `ScriptTextRedaction.swift` | A saved script keeps its code: a text in it stands only where it cannot be typed words (the plain value of an argument its named action does not keep secret, a name, an action's id), and every other text is hidden by its length; under a secret argument nothing stands. A script that cannot be read as JavaScript is withheld whole |

struct ScriptTextRedaction {
    static let mark = "[hidden text, "
    private static let unit = " characters]"

    static func marks(_ script: String) -> Bool {
        script.components(separatedBy: mark).dropFirst().contains { rest in
            let count = rest.prefix(while: \.isNumber)
            return !count.isEmpty && rest.dropFirst(count.count).hasPrefix(unit)
        }
    }

    private static let doors: Set<String> = ["app", "host"]
    private static let compared: Set<String> = ["===", "!==", "==", "!="]
    private static let joined = ["===", "!==", "...", "=>", "==", "!=", ">=", "<=", "?.", "??", "&&", "||"].map { Array($0.utf8) }
    private static let openers: Set<String> = ["(", "[", ",", ":", "=", "?", "...", "&&", "||", "??", "${", "return"]
    private static let operators: Set<String> = [
        "return", "typeof", "case", "in", "of", "delete", "void", "throw", "new", "else", "do", "await", "yield", "instanceof",
    ]

    let secretNames: Set<String>
    let argumentNames: Set<String>
    let takes: (_ action: String, _ name: String) -> Bool
    let isAction: (String) -> Bool

    private enum Kind { case word, number, mark, string, piece, pattern }

    private struct Token {
        let kind: Kind
        let range: Range<Int>
        let text: String
    }

    private enum Shape { case call, group, array, object, block, index, template }

    private struct Frame {
        let shape: Shape
        let open: Int
        var door = false
        var safe = false
        var under = false
        var secret = false
        var action: String?
        var naming = false
        var chain: [String]?
    }

    private struct Text {
        let token: Int
        var safe: Bool
        var secret = false
        var name: String?
    }

    func shown(_ source: String) -> String? {
        let bytes = Array(source.utf8)
        guard let (tokens, comments) = Self.tokens(bytes) else { return nil }
        var placement = Placement(rules: self, tokens: tokens)
        guard let texts = placement.placed() else { return nil }
        let hidden = texts.filter { !$0.safe }
        let long = hidden.map { tokens[$0.token].text }.filter { $0.count >= 4 }
        let short = Set(hidden.filter(\.secret).map { tokens[$0.token].text }.filter { $0.count < 4 && $0.contains(where: Self.isLetter) })
        func holds(_ text: String) -> Bool { short.contains(text) || long.contains { text.contains($0) } }
        var cuts = texts.filter { !$0.safe || holds(tokens[$0.token].text) }.map { (tokens[$0.token].range, tokens[$0.token].text, tokens[$0.token].kind) }
        cuts += tokens.filter { $0.kind == .pattern && holds($0.text) }.map { ($0.range, $0.text, $0.kind) }
        cuts += comments.compactMap { range in
            let text = String(decoding: bytes[range], as: UTF8.self)
            let told = holds(text) || !short.isDisjoint(with: text.split { !Self.isLetter($0) }.map(String.init))
            return told ? (range, text, .piece) : nil
        }
        var out: [UInt8] = []
        var at = 0
        for (range, text, kind) in cuts.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) where range.lowerBound >= at {
            out += bytes[at..<range.lowerBound]
            let shown = "\(Self.mark)\(text.count)\(Self.unit)"
            out += (kind == .number ? "\"\(shown)\"" : shown).utf8
            for byte in bytes[range] where byte == 10 { out += kind == .string ? [92, byte] : [byte] }
            at = range.upperBound
        }
        out += bytes[at...]
        return String(decoding: out, as: UTF8.self)
    }

    private static func isLetter(_ character: Character) -> Bool { character.isLetter || character.isNumber }

    private func plain(_ text: String, secret: Bool) -> Bool {
        let trimmed = text.trimmingCharacters(in: .newlines)
        if trimmed.hasPrefix(Self.mark), trimmed.hasSuffix(Self.unit), trimmed.dropFirst(Self.mark.count).dropLast(Self.unit.count).allSatisfy(\.isNumber) {
            return true
        }
        if text.hasPrefix("{{secret:"), text.hasSuffix("}}"), !text.dropFirst(2).contains("{") { return true }
        return !secret && (text.count <= 3 && !text.contains(where: Self.isLetter) || isAction(text))
    }

    private struct Placement {
        let rules: ScriptTextRedaction
        let tokens: [Token]
        var frames = [Frame(shape: .block, open: -1)]
        var texts: [Text] = []
        var uses: [String: Bool] = [:]
        var typed: Set<String> = []
        var chain: [String]?

        func text(_ index: Int) -> String? { tokens.indices.contains(index) ? tokens[index].text : nil }
        func isMark(_ index: Int, _ value: String) -> Bool {
            tokens.indices.contains(index) && tokens[index].kind == .mark && tokens[index].text == value
        }
        func isOpen(_ name: String) -> Bool {
            guard let frame = frames.last, frame.door, !rules.secretNames.contains(name) else { return false }
            return frame.action.map { rules.takes($0, name) } ?? rules.argumentNames.contains(name)
        }
        func endsValue(_ index: Int) -> Bool {
            guard tokens.indices.contains(index) else { return true }
            let next = tokens[index]
            return next.kind == .word ? !["in", "instanceof"].contains(next.text) : [";", ",", "}"].contains(next.text)
        }
        mutating func used(_ name: String, safe: Bool) {
            uses[name] = (uses[name] ?? true) && safe
            if frames[frames.count - 1].secret || rules.secretNames.contains(name) && frames[frames.count - 1].naming { typed.insert(name) }
        }
        mutating func close(_ shape: Set<Shape>, at index: Int) -> Frame? {
            guard frames.count > 1, let frame = frames.last, shape.contains(frame.shape) else { return nil }
            frames.removeLast()
            return frame
        }

        mutating func placed() -> [Text]? {
            for (index, token) in tokens.enumerated() {
                let safe = frames[frames.count - 1].safe, secret = frames[frames.count - 1].secret
                switch token.kind {
                case .number:
                    chain = nil
                    texts.append(Text(token: index, safe: !secret, secret: secret, name: rules.named(tokens, literal: index, after: index + 1, ends: endsValue)))
                case .pattern:
                    chain = nil
                    let read = isMark(index + 1, ".") && text(index + 2).map { ["test", "exec"].contains($0) } != true
                    texts.append(Text(token: index, safe: !secret && !read || rules.plain(token.text, secret: true)))
                case .word:
                    if isMark(index - 1, ".") || isMark(index - 1, "?.") {
                        chain?.append(token.text)
                        continue
                    }
                    chain = [token.text]
                    if frames[frames.count - 1].naming {
                        if isMark(index + 1, ":") { continue }
                        if isMark(index + 1, ",") || isMark(index + 1, "}") {
                            used(token.text, safe: isOpen(token.text))
                            continue
                        }
                    }
                    if let kind = text(index - 1), tokens[index - 1].kind == .word, ["const", "let", "var"].contains(kind) { continue }
                    used(token.text, safe: safe)
                case .string:
                    chain = nil
                    if frames[frames.count - 1].naming, isMark(index + 1, ":") {
                        let known = rules.argumentNames.contains(token.text) || rules.secretNames.contains(token.text)
                        let nested = frames[frames.count - 1].door && frames[frames.count - 1].action == nil
                        texts.append(Text(token: index, safe: known || nested || rules.plain(token.text, secret: false)))
                        continue
                    }
                    var kept = safe || rules.plain(token.text, secret: secret)
                    if frames[frames.count - 1].shape == .index, isMark(index - 1, "["), isMark(index + 1, "]") { kept = true }
                    if index >= 3, tokens[index - 1].kind == .mark, ScriptTextRedaction.compared.contains(tokens[index - 1].text),
                       tokens[index - 2].kind == .word, isMark(index - 3, ".") || isMark(index - 3, "?.") {
                        kept = kept || !rules.secretNames.contains(tokens[index - 2].text)
                    }
                    texts.append(Text(token: index, safe: kept, secret: secret, name: rules.named(tokens, literal: index, after: index + 1, ends: endsValue)))
                case .piece:
                    texts.append(Text(token: index, safe: safe || rules.plain(token.text, secret: secret), secret: secret))
                case .mark:
                    guard mark(token, at: index, safe: safe, secret: secret) else { return nil }
                }
            }

            guard frames.count == 1 else { return nil }
            for index in texts.indices {
                guard let name = texts[index].name else { continue }
                if typed.contains(name) {
                    texts[index].secret = true
                    texts[index].safe = rules.plain(tokens[texts[index].token].text, secret: true)
                } else if uses[name] == true { texts[index].safe = true }
            }
            return texts
        }

        mutating func mark(_ token: Token, at index: Int, safe: Bool, secret: Bool) -> Bool {
            let before = chain
            chain = nil
            switch token.text {
            case ".", "?.": chain = before
            case "(":
                var frame = Frame(shape: .group, open: index)
                if let before, let root = before.first, ScriptTextRedaction.doors.contains(root) {
                    frame = Frame(shape: .call, open: index, door: true, action: before.dropFirst().joined(separator: "."))
                    if frame.action == "call", tokens.indices.contains(index + 1), tokens[index + 1].kind == .string { frame.action = tokens[index + 1].text }
                }
                frames.append(frame)
            case "[":
                let parent = frames[frames.count - 1]
                if index > 0, ScriptTextRedaction.endsOperand(tokens[index - 1]) {
                    frames.append(Frame(shape: .index, open: index, chain: before))
                } else {
                    frames.append(Frame(shape: .array, open: index, door: parent.safe, safe: parent.safe, secret: parent.secret))
                }
            case "{":
                let parent = frames[frames.count - 1]
                guard index > 0, [.mark, .word].contains(tokens[index - 1].kind), ScriptTextRedaction.openers.contains(tokens[index - 1].text) else {
                    frames.append(Frame(shape: .block, open: index))
                    return true
                }
                let given = parent.shape == .call && (isMark(index - 1, "(") || isMark(index - 1, ","))
                frames.append(Frame(shape: .object, open: index, door: given || parent.safe, under: parent.secret, secret: parent.secret,
                                    action: given ? parent.action : nil, naming: true))
            case "`": frames.append(Frame(shape: .template, open: index, safe: safe, secret: secret))
            case "``": guard close([.template], at: index) != nil else { return false }
            case "${": frames.append(Frame(shape: .index, open: index, safe: safe, secret: secret))
            case "$}": guard close([.index], at: index) != nil else { return false }
            case ")": guard close([.call, .group], at: index) != nil else { return false }
            case "]":
                guard let frame = close([.array, .index], at: index) else { return false }
                if frame.shape == .index {
                    if index == frame.open + 2, tokens[index - 1].kind == .string { chain = frame.chain.map { $0 + [tokens[index - 1].text] } }
                } else { taken(from: frame.open, next: index + 1) }
            case "}":
                guard let frame = close([.object, .block], at: index) else { return false }
                if frame.shape == .object { taken(from: frame.open, next: index + 1) }
            case ":":
                guard frames[frames.count - 1].naming else { return true }
                let name = tokens[index - 1]
                frames[frames.count - 1].naming = false
                let open = [.word, .string, .number].contains(name.kind) && isOpen(name.text)
                frames[frames.count - 1].safe = open
                if rules.secretNames.contains(name.text) || !open && frames[frames.count - 1].action?.isEmpty == false { frames[frames.count - 1].secret = true }
            case "=": frames[frames.count - 1].safe = false
            case ",":
                if frames[frames.count - 1].shape == .object {
                    frames[frames.count - 1].naming = true
                    frames[frames.count - 1].safe = false
                    frames[frames.count - 1].secret = frames[frames.count - 1].under
                }
            case "...": frames[frames.count - 1].naming = false
            default: break
            }
            return true
        }

        mutating func taken(from open: Int, next: Int) {
            guard isMark(next, ".") || isMark(next, "?.") || isMark(next, "[") else { return }
            for index in texts.indices.reversed() {
                guard texts[index].token > open else { break }
                if [.string, .piece].contains(tokens[texts[index].token].kind), !rules.plain(tokens[texts[index].token].text, secret: false) { texts[index].safe = false }
            }
        }
    }

    private func named(_ tokens: [Token], literal: Int, after: Int, ends: (Int) -> Bool) -> String? {
        guard literal >= 3, tokens[literal - 1].text == "=", tokens[literal - 1].kind == .mark, tokens[literal - 2].kind == .word,
              ["const", "let"].contains(tokens[literal - 3].text), ends(after) else { return nil }
        return tokens[literal - 2].text
    }

    private static func endsOperand(_ token: Token) -> Bool {
        switch token.kind {
        case .word: !operators.contains(token.text)
        case .number, .string, .pattern: true
        case .mark: [")", "]", "}", "``"].contains(token.text)
        case .piece: false
        }
    }

    private static func tokens(_ bytes: [UInt8]) -> ([Token], [Range<Int>])? {
        var tokens: [Token] = []
        var comments: [Range<Int>] = []
        var braces: [Bool] = []
        var at = 0
        func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        func add(_ kind: Kind, _ range: Range<Int>, _ value: String? = nil) {
            let written = value ?? text(range)
            tokens.append(Token(kind: kind, range: range, text: [.string, .piece].contains(kind) ? spoken(written) : written))
        }
        func breaks(_ index: Int) -> Bool {
            bytes[index] == 10 || bytes[index] == 13 || bytes[index] == 0xE2 && index + 2 < bytes.count && bytes[index + 1] == 0x80 && [0xA8, 0xA9].contains(bytes[index + 2])
        }
        func template() -> Bool {
            let start = at
            while at < bytes.count {
                if bytes[at] == UInt8(ascii: "\\") { at += 2; continue }
                if bytes[at] == UInt8(ascii: "`") {
                    if at > start { add(.piece, start..<at) }
                    add(.mark, at..<at + 1, "``")
                    at += 1
                    return true
                }
                if bytes[at] == UInt8(ascii: "$"), at + 1 < bytes.count, bytes[at + 1] == UInt8(ascii: "{") {
                    if at > start { add(.piece, start..<at) }
                    add(.mark, at..<at + 2, "${")
                    braces.append(true)
                    at += 2
                    return true
                }
                at += 1
            }
            return false
        }
        func isWord(_ byte: UInt8) -> Bool {
            switch byte {
            case 48...57, 65...90, 97...122, 36, 95, 128...: true
            default: false
            }
        }
        while at < bytes.count {
            let byte = bytes[at], next = at + 1 < bytes.count ? bytes[at + 1] : 0
            switch byte {
            case 9, 10, 11, 12, 13, 32: at += 1
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                let start = at + 1
                at = start
                while at < bytes.count, bytes[at] != byte, bytes[at] != 10, bytes[at] != 13 {
                    at += bytes[at] != UInt8(ascii: "\\") ? 1 : bytes[at...].starts(with: [92, 13, 10]) ? 3 : 2
                }
                guard at < bytes.count, bytes[at] == byte else { return nil }
                add(.string, start..<at)
                at += 1
            case UInt8(ascii: "`"):
                add(.mark, at..<at + 1)
                at += 1
                guard template() else { return nil }
            case UInt8(ascii: "/") where next == UInt8(ascii: "/"):
                let start = at
                while at < bytes.count, !breaks(at) { at += 1 }
                comments.append(start + 2..<at)
            case UInt8(ascii: "/") where next == UInt8(ascii: "*"):
                let start = at
                at += 2
                while at + 1 < bytes.count, !(bytes[at] == UInt8(ascii: "*") && bytes[at + 1] == UInt8(ascii: "/")) { at += 1 }
                guard at + 1 < bytes.count else { return nil }
                comments.append(start + 2..<at)
                at += 2
            case UInt8(ascii: "/") where tokens.last.map(endsOperand) != true:
                let start = at
                var grouped = false
                at += 1
                while at < bytes.count, !breaks(at), grouped || bytes[at] != UInt8(ascii: "/") {
                    if bytes[at] == UInt8(ascii: "\\") { at += 2; continue }
                    if bytes[at] == UInt8(ascii: "[") { grouped = true }
                    if bytes[at] == UInt8(ascii: "]") { grouped = false }
                    at += 1
                }
                guard at < bytes.count, bytes[at] == UInt8(ascii: "/") else { return nil }
                add(.pattern, start + 1..<at)
                at += 1
                while at < bytes.count, isWord(bytes[at]) { at += 1 }
            case UInt8(ascii: "{"):
                braces.append(false)
                add(.mark, at..<at + 1)
                at += 1
            case UInt8(ascii: "}"):
                guard let inTemplate = braces.popLast() else { return nil }
                add(.mark, at..<at + 1, inTemplate ? "$}" : "}")
                at += 1
                if inTemplate { guard template() else { return nil } }
            case _ where isWord(byte):
                let start = at
                while at < bytes.count, isWord(bytes[at]) { at += 1 }
                guard !text(start..<at).contains(where: \.isWhitespace) else { return nil }
                add((48...57).contains(byte) ? .number : .word, start..<at)
            default:
                if bytes[at...].starts(with: "<!--".utf8) || bytes[at...].starts(with: "-->".utf8) { return nil }
                let mark = joined.first { bytes[at...].starts(with: $0) } ?? [byte]
                add(.mark, at..<at + mark.count)
                at += mark.count
            }
        }
        return braces.isEmpty ? (tokens, comments) : nil
    }

    private static func spoken(_ raw: String) -> String {
        guard raw.contains("\\") else { return raw }
        var rest = raw.utf16[...], said: [UInt16] = []
        func number(_ digits: Int, radix: Int) -> UInt32? {
            guard rest.count >= digits, let text = String(rest.prefix(digits)), let value = UInt32(text, radix: radix) else { return nil }
            rest = rest.dropFirst(digits)
            return value
        }
        func say(_ value: UInt32?) {
            guard let value else { return }
            if let unit = UInt16(exactly: value) { said.append(unit) } else if let scalar = Unicode.Scalar(value) { said += Array(String(scalar).utf16) }
        }
        while let unit = rest.popFirst() {
            guard unit == 92, let next = rest.popFirst() else {
                said.append(unit)
                continue
            }
            switch next {
            case 110: said.append(10)
            case 114: said.append(13)
            case 116: said.append(9)
            case 98: said.append(8)
            case 102: said.append(12)
            case 118: said.append(11)
            case 10, 0x2028, 0x2029: break
            case 13: if rest.first == 10 { rest = rest.dropFirst() }
            case 120: say(number(2, radix: 16))
            case 117:
                if rest.first == 123, let end = rest.firstIndex(of: 125) {
                    say(String(rest[rest.index(after: rest.startIndex)..<end]).flatMap { UInt32($0, radix: 16) })
                    rest = rest[rest.index(after: end)...]
                } else { say(number(4, radix: 16)) }
            case 48...55:
                var value = UInt32(next - 48), read = 1
                while read < 3, let digit = rest.first, (48...55).contains(digit), value * 8 + UInt32(digit - 48) <= 255 {
                    value = value * 8 + UInt32(digit - 48)
                    rest = rest.dropFirst()
                    read += 1
                }
                say(value)
            default: said.append(next)
            }
        }
        return String(decoding: said, as: UTF16.self)
    }
}
