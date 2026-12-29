import Foundation
import NativeAgentCore
import NativeAgentShared
import NaturalLanguage
// Blueprint: | `CognitiveSubstrate+CapsuleSoundEcho.swift` | Sound hears the user's continuations and measures a rising phrase or shape against the agent's own earlier speech |

extension CognitiveSubstrate {
    package struct Sound: Sendable {
        private static let window = 64
        package static let reach = window + 48
        package typealias Exchange = (mine: String, theirs: String, at: Date)
        package typealias Speech = (mine: Bool, text: String, at: Date, quotable: Bool)
        let scope: String
        let exchange: Exchange?
        private let replies: [Speech]
        private let echo: Echo?

        package init(scope: String, exchange: Exchange?, recent: [Speech], message: String, at now: Date, context: ContextPreparedTurn?) {
            self.scope = scope
            self.exchange = exchange
            var replies: [Speech] = [], earlier: [String] = [], user = [message]
            for line in recent {
                let gap = (replies.last?.at ?? now).timeIntervalSince(line.at)
                if replies.count == Self.window || gap > 3_600 || now.timeIntervalSince(line.at) > 21_600 {
                    if line.mine { earlier.append(line.text) }
                } else if line.mine {
                    replies.append(line)
                } else {
                    user.append(line.text)
                }
            }
            self.replies = replies
            echo = replies.count < 4 ? nil : Self.strongest(in: replies, user: user, context: context, earlier: earlier)
        }
    }

    package static let soundCountPrefix = "My last "

    func soundLines(_ sound: Sound?, state: inout CognitiveCapsulePresentationState) -> (exchange: String?, habit: String?) {
        guard let sound else { return (nil, nil) }
        let notice = sound.notice(shown: &state.shownHabits)
        guard let pair = sound.exchange,
              [pair.mine, pair.theirs].allSatisfy({ isUsefulCapsuleSignalText($0) && !isOperationalSubconsciousNoise($0.lowercased()) })
        else { return (nil, notice) }
        let date = MemoryDataProvenance.dayKey(pair.at)
        return ("- Sound: \(date) · I said “\(pair.mine)” · The user said “\(pair.theirs)”", notice)
    }
}

extension CognitiveSubstrate.Sound {
    private struct Sample {
        let anchor: String
        let example: String
        let strength: Int
        let neighbor: String?
        var repeated = false
    }

    private struct Echo: Sendable {
        let form: String
        var hits: [Int] = []
        var examples: [String] = []
        var strength = 0
        var repeated = 0
        var usual = 0
        var neighbors = Set<String>()

        var shape: Bool { form.hasPrefix("~") }
        var span: Int { (hits.last ?? 0) + 1 }

        mutating func hear(_ sample: Sample, at index: Int, quotable: Bool) {
            if let last = hits.last, index - last > 3 { return }
            hits.append(index)
            strength += sample.strength
            if sample.repeated { repeated += 1 }
            if let neighbor = sample.neighbor { neighbors.insert(neighbor) }
            if quotable, examples.count < 2, !examples.contains(sample.example) {
                examples.append(sample.example)
            }
        }

        func standsOut(against earlier: Int) -> Bool {
            guard hits.first == 0, hits.count >= 4, hits[3] < 6, hits.count * 3 >= span * 2,
                  repeated * 3 < hits.count, !examples.isEmpty else { return false }
            if shape && examples.count < 2 { return false }
            if earlier > 0 && usual * 2 * span >= earlier * hits.count { return false }
            if strength >= hits.count * 3 { return true }
            guard neighbors.count >= 3 else { return false }
            return strength >= hits.count * 2 || (earlier >= 12 && usual == 0) || (earlier == 0 && form.utf8.count >= 5)
        }

        var rank: (Int, Int, String) {
            (hits.count, strength - usual, form)
        }
    }

    private static func strongest(in replies: [Speech], user: [String], context: ContextPreparedTurn?, earlier: [String]) -> Echo? {
        let breaker = NLTokenizer(unit: .word)
        var shared = Set<String>(), shapes = Set<String>()
        for text in user {
            var moves = Set<String>()
            Self.forms(in: text, breaker: breaker, quoting: true) { form, sample in
                shared.insert(sample.anchor)
                if form.hasPrefix("~") { moves.insert(form) }
            }
            shared.formUnion(shapes.intersection(moves))
            shapes.formUnion(moves)
        }
        if let context {
            for item in context.packet.selectedItems where item.pointer.kind == .correction || item.pointer.kind == .memory {
                let atoms = context.generation.atoms(id: item.pointer.atomID)
                guard atoms.contains(where: { ContextCorrectionScope.isStandingAgreement($0.draft) }) else { continue }
                Self.forms(in: item.text, breaker: breaker, quoting: true) { _, sample in shared.insert(sample.anchor) }
            }
        }

        var echoes: [String: Echo] = [:]
        var starts: Set<Character>?
        for (index, reply) in replies.enumerated() {
            var heard: [String: Sample] = [:]
            Self.forms(in: reply.text, breaker: breaker, starts: starts) { form, sample in
                guard index == 0 || echoes[form] != nil, !shared.contains(form), !shared.contains(sample.anchor) else { return }
                if let other = heard[form] {
                    var strongest = other.strength >= sample.strength ? other : sample
                    strongest.repeated = true
                    heard[form] = strongest
                } else { heard[form] = sample }
            }
            for (form, sample) in heard {
                echoes[form, default: Echo(form: form)].hear(sample, at: index, quotable: reply.quotable)
            }
            if index == 5 { echoes = echoes.filter { $0.value.hits.count >= 4 } }
            if echoes.isEmpty { return nil }
            if index == 0 || index == 5 { starts = Set(echoes.keys.compactMap(\.first)) }
        }
        echoes = echoes.filter { $0.value.hits.count >= 4 && $0.value.hits.count * 3 >= $0.value.span * 2 }
        guard !echoes.isEmpty else { return nil }
        for text in earlier {
            var seen = Set<String>()
            Self.forms(in: text, breaker: breaker, starts: starts) { form, _ in
                if echoes[form] != nil, seen.insert(form).inserted { echoes[form]?.usual += 1 }
            }
        }
        return echoes.values.filter { $0.standsOut(against: earlier.count) }.max { $0.rank < $1.rank }
    }

    fileprivate func notice(shown: inout Set<String>) -> String? {
        let prefix = String(fnv1a64(scope)) + ":"
        guard let first = replies.first, let oldest = replies.last else { return nil }
        shown = shown.filter { entry in
            guard entry.hasPrefix(prefix) else { return true }
            guard let stamp = entry.split(separator: ":").last.flatMap({ Double($0) }) else { return false }
            return stamp >= oldest.at.timeIntervalSince1970 && stamp <= first.at.timeIntervalSince1970
        }
        guard let echo, let last = echo.hits.last else { return nil }
        let key = prefix + String(fnv1a64(echo.form)) + ":"
        if let previous = shown.first(where: { $0.hasPrefix(key) }) {
            let parts = previous.dropFirst(key.count).split(separator: ":")
            if parts.count == 2, let count = Int(parts[0]), let stamp = Double(parts[1]),
               stamp >= replies[last].at.timeIntervalSince1970 {
                let fresh = echo.hits.prefix { replies[$0].at.timeIntervalSince1970 > stamp }.count
                guard echo.hits.count > count, fresh >= max(4, count / 2) else { return nil }
            }
        }
        let examples = echo.examples.prefix(echo.shape ? 2 : 1).map { "“" + $0 + "”" }.joined(separator: " / ")
        let duration = MacChatTurnCardFormat.duration(first.at.timeIntervalSince(replies[last].at))
        shown = shown.filter { !$0.hasPrefix(key) }
        shown.insert(key + String(echo.hits.count) + ":" + String(first.at.timeIntervalSince1970))
        let pattern = echo.shape ? "like" : "with"
        return "- Sound: \(CognitiveSubstrate.soundCountPrefix)\(echo.span) replies (\(duration)) · \(echo.hits.count) \(pattern) \(examples)"
    }
}

extension CognitiveSubstrate.Sound {
    private struct Clause {
        var before: Character?
        var words: [String] = []
        var after: Character?
        var emphasized = false

        func emit(opening: Bool, closing: Bool, starts: Set<Character>?, quoting: Bool, _ take: (String, Sample) -> Void) {
            let ends = after == nil || after?.unicodeScalars.first?.properties.isSentenceTerminal == true
            let pause = before?.unicodeScalars.first?.properties.isTerminalPunctuation == true
                && before?.unicodeScalars.first?.properties.isSentenceTerminal == false
            let aside = pause && ends && (words.count == 1 || emphasized && words.count == 2)
            let edge = opening || closing
            let compact = words.count <= 3 && edge
            let left = before.map { String($0) + " " } ?? ""
            let right = after.map(String.init) ?? ""
            for start in words.indices {
                let canFrame = start == 0 && (aside || compact)
                let emoji = Self.emoji(words[start].first)
                if !canFrame, !emoji, let starts, let first = words[start].first, !starts.contains(first) { continue }
                var run = "", anchor = ""
                let limit = quoting && !canFrame ? start + 1 : min(words.count, start + 6)
                for end in start..<limit {
                    let word = words[end]
                    if word.utf8.count > anchor.utf8.count { anchor = word }
                    if !run.isEmpty { run += TextBoundary.space(run.last, word.first) }
                    run += word
                    guard run.utf8.count <= 72, run.count <= 24 else { break }
                    let whole = start == 0 && end == words.count - 1
                    let anchored = (start == 0 && opening) || (end == words.count - 1 && closing)
                    let strength: Int
                    if whole && aside { strength = 10 }
                    else if emoji && start == end { strength = 7 }
                    else if whole && (compact || emphasized) { strength = 6 }
                    else if start != end { strength = min(5, 1 + end - start) }
                    else if anchored && run.utf8.count >= 3 { strength = 3 }
                    else { strength = 1 }
                    let example = whole && aside ? left + run + right : run
                    let neighbor = end + 1 < words.count ? words[end + 1] : start > 0 ? words[start - 1] : nil
                    take(run, Sample(anchor: anchor, example: example, strength: strength, neighbor: neighbor))
                    if whole && (aside || (compact && opening != closing)) && run.count <= 12 {
                        let frame: String
                        if aside { frame = "~pause." }
                        else if opening { frame = "~^" + right }
                        else { frame = "~" + left + right + "$" }
                        let example = aside ? left + run + right : opening ? run + right + "…" : "…" + run + right
                        take(frame, Sample(anchor: anchor, example: example, strength: aside ? 8 : 3, neighbor: nil))
                    }
                    if emoji && anchored && start == end && words.count > 1 {
                        take(opening && start == 0 ? "~^emoji" : "~emoji$", Sample(anchor: anchor, example: run, strength: 5, neighbor: nil))
                    }
                }
            }
        }

        static func emoji(_ character: Character?) -> Bool {
            guard let character, let properties = character.unicodeScalars.first?.properties else { return false }
            return properties.isEmojiPresentation || (properties.isEmoji && character.unicodeScalars.contains("\u{FE0F}"))
        }
    }

    private static func forms(in text: String, breaker: NLTokenizer, starts: Set<Character>? = nil,
                              quoting: Bool = false, _ take: (String, Sample) -> Void) {
        var clause = Clause(), pending: Clause?
        var opening = true, quoted = false, code = false, block = false, newLine = true
        var word = ""
        func finishWord() {
            guard !word.isEmpty else { return }
            clause.words.append(contentsOf: TextBoundary.parted(word.lowercased(), by: breaker))
            word = ""
        }
        func pause(_ mark: Character?) {
            finishWord()
            guard !clause.words.isEmpty else { return }
            if let pending {
                pending.emit(opening: opening, closing: false, starts: starts, quoting: quoting, take)
                opening = false
            }
            clause.after = mark
            pending = clause
            clause = Clause(before: mark)
        }
        for index in text.indices {
            let ch = text[index]
            guard let properties = ch.unicodeScalars.first?.properties else { continue }
            if ch.isNewline {
                pause(nil)
                newLine = true
                block = false
                quoted = false
                continue
            }
            if newLine, ch == ">" { block = true }
            if !ch.isWhitespace { newLine = false }
            if block && !quoting { continue }
            if ch == "`" {
                pause(nil)
                code.toggle()
                continue
            }
            if code && !quoting { continue }
            if properties.isQuotationMark {
                let next = text.index(after: index)
                if ch == "'" || ch == "’", !word.isEmpty, next < text.endIndex, text[next].isLetter {
                    word.append("’")
                    continue
                }
                pause(nil)
                quoted.toggle()
                continue
            }
            if quoted && !quoting { continue }
            if Clause.emoji(ch) {
                finishWord()
                clause.words.append(String(ch))
            } else if ch.isLetter || ch.isNumber {
                word.append(ch)
            } else if ch == "*" || ch == "_" {
                finishWord()
                clause.emphasized = true
            } else if ch.isWhitespace {
                finishWord()
            } else {
                pause(ch)
            }
        }
        pause(nil)
        pending?.emit(opening: opening, closing: true, starts: starts, quoting: quoting, take)
    }
}
