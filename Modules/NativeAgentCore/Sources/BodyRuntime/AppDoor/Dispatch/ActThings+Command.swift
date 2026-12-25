import DeskCore
import Foundation
import NativeAgentCore
// Blueprint: | `ActThings+Command.swift` | A command and its launch folder key one reading of the literal files and working folders, shared from the round through execution, the act's account and Make |

extension ActThings {
    struct Command: Hashable, Sendable, NativeAgentCore.TurnPart {
        static let unset: [Command: Paths] = [:]
        let text: String
        let cwd: String

        func paths() -> Paths {
            var paths = Paths(), base = URL(fileURLWithPath: cwd, isDirectory: true)
            func resolve(_ word: String) -> URL? {
                guard !word.isEmpty, word.utf8.count <= 1_024, !word.contains("://"),
                      !word.contains(where: { $0.isNewline || $0 == "\0" }) else { return nil }
                if word.hasPrefix("~") {
                    guard word == "~" || word.hasPrefix("~/") else { return nil }
                    return URL(fileURLWithPath: (word as NSString).expandingTildeInPath).standardizedFileURL
                }
                return URL(fileURLWithPath: word, relativeTo: base).absoluteURL.standardizedFileURL
            }
            func take(_ word: String, redirect: Bool) {
                guard let file = resolve(word) else { return }
                paths.files.insert(file.path)
                if redirect { paths.redirects.insert(file.path) }
            }
            for step in ShellWords.commands(in: text) {
                let args = Array(step.literals.drop(while: { $0?.prefixMatch(of: /[A-Za-z_][A-Za-z0-9_]*=/) != nil }))
                let program = args.first ?? nil
                if !args.isEmpty && program == nil { break }
                if let program {
                    if program.contains("=") || program.hasPrefix("-") { break }
                    switch program {
                    case "if", "while", "until", "for", "case", "select", "function", "eval", "source", ".", "pushd", "popd": return paths
                    default: break
                    }
                }
                for file in step.redirects { take(file, redirect: true) }
                if program == "cd" {
                    let target = args.dropFirst().drop(while: { $0 == "--" || $0 == "-L" })
                    guard target.count == 1, let word = target.first ?? nil, !word.hasPrefix("-"),
                          let folder = resolve(word), FileManager.default.isExecutableFile(atPath: folder.path),
                          (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { break }
                    base = URL(fileURLWithPath: folder.path, isDirectory: true)
                } else {
                    paths.folders.insert(base.path)
                    var programText = false
                    for arg in args {
                        if programText { programText = false; continue }
                        guard let word = arg else { continue }
                        if word == "--command" || word == "--eval" || word.wholeMatch(of: /-[a-zA-Z]*[ce]/) != nil {
                            programText = true
                            continue
                        }
                        guard word.contains("/") || word.contains(".") else { continue }
                        if word.hasPrefix("-") {
                            if word.hasPrefix("--"), !word.hasPrefix("--command="), !word.hasPrefix("--eval="), let equal = word.firstIndex(of: "=") {
                                take(String(word[word.index(after: equal)...]), redirect: false)
                            }
                        } else { take(word, redirect: false) }
                    }
                    if step.end == .success { break }
                }
                if step.isCut || step.end == .stop { break }
            }
            return paths
        }
    }

    struct Launch: Sendable {
        let paths: Paths
        let before: [String: DeskThing]
        let began: Date

        init(_ paths: Paths) {
            self.paths = paths
            before = paths.files.reduce(into: [:]) { files, path in
                files[path] = DeskThing.file(URL(fileURLWithPath: path)) ?? (try? DeskThing.missing(path))
            }
            began = Date()
        }
    }

    struct Paths: Sendable {
        var files: Set<String> = []
        var redirects: Set<String> = []
        var folders: Set<String> = []
    }
}
