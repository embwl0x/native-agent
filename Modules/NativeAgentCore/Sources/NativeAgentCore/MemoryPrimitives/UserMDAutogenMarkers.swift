import Foundation

// Blueprint: | `UserMDAutogenMarkers.swift` | `UserMDAutogenMarkers`, `promptByteCap`: markers and picture bound |

public enum UserMDAutogenMarkers {
    public static let preambleStart = "<!-- USER_PREAMBLE_START -->"
    public static let preambleEnd = "<!-- USER_PREAMBLE_END -->"
    public static let bodyStart = "<!-- USER_MD_AUTOGEN_START -->"
    public static let bodyEnd = "<!-- USER_MD_AUTOGEN_END -->"

    public static let recallFloorRows = 5
    public static let recallFloorRowCharacters = 1_200
    public static let recallFloorCharacters = recallFloorRows * recallFloorRowCharacters
    public static let promptByteCap = recallFloorCharacters

    public static func promptText(_ document: String, userMemoryCore: [String]) -> String {
        let carried = carry(document, userMemoryCore: userMemoryCore)
        return ([carried.preamble].filter { !$0.isEmpty } + carried.facts.map { "- " + $0 })
            .joined(separator: "\n\n")
    }

    public static func userSection(_ document: String, userMemoryCore: [String]) -> String {
        let facts = carry(document, userMemoryCore: userMemoryCore).facts
        return facts.isEmpty ? "" : "# USER\n" + facts.map { "- " + $0 }.joined(separator: "\n\n")
    }

    private static func carry(_ document: String, userMemoryCore: [String]) -> (preamble: String, facts: [String]) {
        let preamble: String
        if let start = document.range(of: preambleStart),
           let end = document.range(of: preambleEnd, range: start.upperBound..<document.endIndex) {
            preamble = String(document[start.upperBound..<end.lowerBound])
        } else if let start = document.range(of: bodyStart) {
            preamble = String(document[..<start.lowerBound])
        } else {
            preamble = document
        }
        let budget = promptByteCap - "# USER\n".utf8.count
        var result = ""
        var facts: [String] = []
        var bytes = 0
        for character in preamble.trimmingCharacters(in: .whitespacesAndNewlines) {
            let size = String(character).utf8.count
            guard bytes + size <= budget else { break }
            result.append(character)
            bytes += size
        }
        for fact in userMemoryCore {
            let size = (result.isEmpty && facts.isEmpty ? 0 : 2) + "- ".utf8.count + fact.utf8.count
            guard bytes + size <= budget else { continue }
            facts.append(fact)
            bytes += size
        }
        return (result, facts)
    }
}
