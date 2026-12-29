import Foundation
// Blueprint: | `ShellWords.swift` | Shell words, redirects and cuts for Trust, with the literal arguments, literal file redirects and boundaries a file account can follow without evaluating the shell |

package enum ShellWords {
    package struct Command: Sendable {
        package enum End: Sendable { case sequence, success, stop }
        package var words: [String] = []
        private static let openers: Set<String> = ["if", "then", "elif", "else", "while", "until", "do", "time", "!", "{"]
        var invocation: ArraySlice<String> {
            words.drop(while: { Self.openers.contains($0) || $0.prefixMatch(of: /[A-Za-z_][A-Za-z0-9_]*=/) != nil })
        }
        var program: String? { invocation.first.map { URL(fileURLWithPath: $0).lastPathComponent } }
        package var files: [String] = []
        package var isCut = false
        package var literals: [String?] = []
        package var redirects: [String] = []
        package var end = End.sequence
    }

    package static func commands(in text: some StringProtocol) -> [Command] {
        let text = Array(text)
        var commands = [Command()], word: String?, quote: Character?, redirecting = false, at = 0
        var literal = true, file = false, opaque = false
        func close() {
            guard let said = word else { return }
            let last = commands.count - 1
            let path = literal && !opaque && !said.isEmpty ? said : nil
            if redirecting {
                commands[last].files.append(said)
                if file, let path { commands[last].redirects.append(path) }
            } else {
                if !said.isEmpty { commands[last].words.append(said) }
                commands[last].literals.append(path)
            }
            word = nil
            literal = true
            redirecting = false
        }
        func next(_ end: Command.End) {
            close()
            redirecting = false
            let last = commands.count - 1
            if commands[last].end != .stop { commands[last].end = end }
            commands.append(Command())
        }
        func say(_ character: Character) {
            if word == nil { word = "" }
            word?.append(character)
        }
        while at < text.count {
            let character = text[at], following = at + 1 < text.count ? text[at + 1] : nil
            at += 1
            if quote == "'" {
                if character == "'" { quote = nil } else { say(character) }
            } else if character == "\\" {
                if let following, !following.isNewline {
                    if quote != nil && !"\\`$\"".contains(following) || word == nil && following == "~" { literal = false }
                    say(following)
                } else if following == nil { literal = false }
                at += 1
            } else if quote != nil {
                if character == "$" || character == "`" { literal = false }
                if character == "`" || character == "$" && following == "(" { opaque = true }
                if character == "\"" { quote = nil } else { say(character) }
            } else if character == "\"" || character == "'" {
                if word == nil && following == "~" { literal = false }
                quote = character
                word = word ?? ""
            } else if character == "#", word == nil {
                while at < text.count, !text[at].isNewline { at += 1 }
            } else if "<>".contains(character) {
                if word?.allSatisfy(\.isNumber) == true { word = nil; literal = true } else { close() }
                redirecting = true
                file = following != "&" && !(character == "<" && following == "<")
                if character == "<", following == "<" { commands[commands.count - 1].end = .stop }
                while at < text.count, "<>&|".contains(text[at]) { at += 1 }
            } else if "()`".contains(character) {
                opaque = true
                close()
                if character != ")", redirecting || !commands[commands.count - 1].words.isEmpty { commands[commands.count - 1].isCut = true }
                next(.stop)
            } else if ";|&".contains(character) || character.isNewline {
                if character == "&", following == "&" { next(.success) }
                else if character != "&" || following != ">" { next(character == ";" || character.isNewline ? .sequence : .stop) }
            } else if character.isWhitespace {
                close()
            } else {
                if "$*?[{}".contains(character) { literal = false }
                say(character)
            }
        }
        if quote != nil { literal = false }
        close()
        return commands.filter { !$0.words.isEmpty || !$0.files.isEmpty }
    }
}
