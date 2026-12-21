import Foundation
// Blueprint: | `ShellWords.swift` | `ShellWords`: the window's small shared phrases, said one way everywhere (a step's place in a sequence) |

enum ShellWords {
    static func step(_ index: Int, of count: Int) -> String {
        "Step \(index) of \(count)"
    }
}
