// Blueprint: | `PartFaceSnapshot+Text.swift` | Snapshot prose and native levers for the agent door and Telegram |

extension PartFaceSnapshot {
    public func text(title: String, lineLimit: Int? = nil, door: Bool = false, page: String? = nil,
                     tableReadings: [String: PartFace.TableReading] = [:], includeTableBoundaries: Bool = true) -> String {
        var blocks: [String] = []
        let drawn = drawnFace
        if includeTableBoundaries, !tableReadings.isEmpty, let drawn {
            let boundaries = drawn.tableBoundaries(tableReadings)
            if !boundaries.isEmpty { blocks.append(boundaries.joined(separator: "\n")) }
        }
        if let drawn, let header = PartFace(title: drawn.title, line: drawn.line, sections: [], opened: drawn.opened)
            .text(lineLimit: lineLimit, door: door).nonEmpty {
            blocks.append(header)
        }
        let leversLast = door && page == "desk" && drawn != nil
        let leverWords = levers.flatMap { PartFace(sections: $0).text(lineLimit: lineLimit, door: door, page: leversLast ? page : nil).nonEmpty }
        if !leversLast, let leverWords { blocks.append(leverWords) }
        if let drawn {
            if let words = PartFace(sections: drawn.sections, detail: drawn.detail).text(lineLimit: lineLimit, door: door, page: page,
                tableReadings: tableReadings, includeTableBoundaries: false).nonEmpty {
                blocks.append(words)
            }
        } else {
            blocks.append(error?.message ?? title + " is " + status.rawValue + ".")
            if let keyLevers, let words = PartFace(sections: keyLevers).text(lineLimit: lineLimit, door: door).nonEmpty { blocks.append(words) }
        }
        if leversLast, let leverWords { blocks.append(leverWords) }
        return blocks.joined(separator: "\n\n")
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
