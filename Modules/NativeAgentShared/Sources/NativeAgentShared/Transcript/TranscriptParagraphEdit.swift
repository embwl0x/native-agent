import Foundation
// Blueprint: | `TranscriptParagraphEdit.swift` | `TranscriptParagraphEdit`: one run of paragraphs replaced by another, the edits that turn one page into the next, and whether edits fit the page they are for |

public struct TranscriptParagraphEdit: Equatable, Sendable {
    public var start: Int
    public var removed: Int
    public var inserted: [TranscriptRenderedParagraph]
}

extension TranscriptParagraphEdit {
    static func check(_ edits: [TranscriptParagraphEdit], over known: Int) throws {
        var end = 0
        for edit in edits {
            guard edit.start >= end, edit.start <= known, edit.removed >= 0, edit.removed <= known - edit.start else {
                throw CocoaError(.coderReadCorrupt, userInfo: [NSLocalizedDescriptionKey: "The transcript script has an invalid paragraph range."])
            }
            end = edit.start + edit.removed
        }
    }

    static func between(_ old: ArraySlice<TranscriptRenderedParagraph>, _ new: ArraySlice<TranscriptRenderedParagraph>) -> [TranscriptParagraphEdit] {
        if old.startIndex != new.startIndex || !old.elementsEqual(new, by: { $0.block.id == $1.block.id }) {
            let positions = Dictionary(new.indices.lazy.map { (new[$0].block.id, $0) }, uniquingKeysWith: { first, _ in first })
            var edits: [TranscriptParagraphEdit] = []
            var from = old.startIndex, to = new.startIndex
            while true {
                var sharedOld = from
                var sharedNew: Int?
                while sharedOld < old.endIndex {
                    if let position = positions[old[sharedOld].block.id], position >= to, new[position] == old[sharedOld] {
                        sharedNew = position
                        break
                    }
                    sharedOld += 1
                }
                let endNew = sharedNew ?? new.endIndex
                if sharedOld > from || endNew > to {
                    edits.append(TranscriptParagraphEdit(start: from, removed: sharedOld - from, inserted: Array(new[to..<endNew])))
                }
                guard sharedNew != nil else { return edits }
                from = sharedOld + 1
                to = endNew + 1
            }
        }
        var edits: [TranscriptParagraphEdit] = []
        var start: Int?
        for index in old.indices {
            if old[index] != new[index] {
                if start == nil { start = index }
            } else if let from = start {
                edits.append(TranscriptParagraphEdit(start: from, removed: index - from, inserted: Array(new[from..<index])))
                start = nil
            }
        }
        if let from = start { edits.append(TranscriptParagraphEdit(start: from, removed: old.endIndex - from, inserted: Array(new[from...]))) }
        return edits
    }
}
