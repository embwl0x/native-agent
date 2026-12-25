import Foundation
// Blueprint: | `ZoneThing+Bounds.swift` | What one record holds: the most a body may weigh, the part of it a row and a message may take, and words cut at a whole character |

extension ZoneThing {
    public static let bodyLimit = 700 * 1024
    public static let contentLimit = 512 * 1024
    public static let excerptLimit = 64 * 1024

    public static func start(of words: String, _ bytes: Int = excerptLimit) -> String {
        guard words.utf8.count > bytes else { return words }
        var end = words.utf8.index(words.startIndex, offsetBy: bytes)
        while end.samePosition(in: words) == nil { end = words.utf8.index(before: end) }
        return String(words[..<end])
    }
}
