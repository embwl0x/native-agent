import Foundation
import NativeAgentShared
// Blueprint: | `BotDefinition+Notebook.swift` | A helper's notebook: whole dated notes, each with the run and conversation that taught it, the newest kept within 4,000 rendered characters |

public struct BotNote: Codable, Equatable, Sendable {
    public let at: Date
    public let text: String
    public var run: String? = nil
    public var conversation: String? = nil
}

public enum BotNotebookEdit: Sendable, Equatable {
    case keep(String, run: String? = nil, conversation: String? = nil)
    case clear
}

extension BotDefinition {
    static let notebookBound = 4_000
    static let noteBound = 600
    static let longestNote = notebookBound - 12

    var authored: BotDefinition {
        var definition = self
        definition.notebook = nil
        return definition
    }

    mutating func apply(_ edit: BotNotebookEdit, at: Date) {
        guard case .keep(let text, let run, let conversation) = edit else { notebook = nil; return }
        var kept: [BotNote] = []
        var size = 0
        for note in ((notebook ?? []) + [BotNote(at: at, text: text, run: run, conversation: conversation)]).reversed() {
            let added = Self.line(note).count + (kept.isEmpty ? 0 : 1)
            guard size + added <= Self.notebookBound else { break }
            size += added
            kept.append(note)
        }
        notebook = kept.isEmpty ? nil : Array(kept.reversed())
    }

    var notebookText: String? {
        guard let notebook, !notebook.isEmpty else { return nil }
        return notebook.map { Self.line($0) }.joined(separator: "\n")
    }

    private static func line(_ note: BotNote) -> String {
        NativeTimestampFormat.calendarDay(note.at) + ": " + note.text
    }
}
