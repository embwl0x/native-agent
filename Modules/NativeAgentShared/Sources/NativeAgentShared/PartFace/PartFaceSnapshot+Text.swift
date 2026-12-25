// Blueprint: | `PartFaceSnapshot+Text.swift` | Snapshot prose and native levers for the agent door and Telegram, in the order the page draws them: levers first, a folded lever last |

extension PartFaceSnapshot {
    public func text(title: String, lineLimit: Int? = nil, door: Bool = false, page: String? = nil,
                     tableReadings: [String: PartFace.TableReading] = [:], includeTableBoundaries: Bool = true, includeAccountBalance: Bool = false) -> String {
        var blocks: [String] = []
        let drawn = drawnFace
        if includeTableBoundaries, !tableReadings.isEmpty, let drawn {
            let boundaries = drawn.tableBoundaries(tableReadings)
            if !boundaries.isEmpty { blocks.append(boundaries.joined(separator: "\n")) }
        }
        if let drawn {
            var header = PartFace(title: drawn.title, line: drawn.line, sections: [], opened: drawn.opened)
            if door, let opened = drawn.opened, let heading = drawn.sections.first?.title,
               PartFace.oneLine(heading, limit: 0) == opened.title { header.opened = nil }
            var words = header.text(lineLimit: lineLimit, door: door)
            if let opened = drawn.opened, header.opened == nil {
                if !words.isEmpty { words += "\n" }
                words += PartFace.oneLine("Open " + opened.link, limit: lineLimit ?? 1_200)
            }
            if !words.isEmpty { blocks.append(words) }
        }
        let onDesk = door && page == "desk" && drawn != nil
        func leverWords(_ sections: [PartFace.Section]) -> String? {
            PartFace(sections: sections).text(lineLimit: lineLimit, door: door, page: onDesk ? page : nil).nonEmpty
        }
        if let words = leverWords((levers ?? []).filter { $0.folded != true }) { blocks.append(words) }
        if let drawn {
            if let words = PartFace(sections: drawn.sections, detail: drawn.detail).text(lineLimit: lineLimit, door: door, page: page,
                overview: true, tableReadings: tableReadings, includeTableBoundaries: false, includeAccountBalance: includeAccountBalance).nonEmpty {
                blocks.append(words)
            }
        } else {
            blocks.append(error?.message ?? title + " is " + status.rawValue + ".")
            if let keyLevers, let words = PartFace(sections: keyLevers).text(lineLimit: lineLimit, door: door).nonEmpty { blocks.append(words) }
        }
        if let words = leverWords((levers ?? []).filter { $0.folded == true }) { blocks.append(words) }
        return blocks.joined(separator: "\n\n")
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
