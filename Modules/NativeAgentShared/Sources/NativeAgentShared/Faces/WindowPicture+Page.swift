// Blueprint: | `WindowPicture+Page.swift` | A page as the window keeps it between two runs: its words and links at rest, without anything that asks for an answer, runs, counts or says how something stands; and `searchless`, the Memories page without the rows its own search field stands for, named by their ids, as the live page and its picture both draw it |

extension PartFace {
    public var pictured: PartFace {
        let still = stilled()
        return PartFace(title: still.title, line: nil, sections: zip(sections, still.sections).compactMap { drawn, still in
            guard !FaceFence.keepsMain(drawn), drawn.block.map(\.isOnlyWords) != false else { return nil }
            var still = still
            still.rows = still.rows.map(\.pictured)
            return still
        }, columns: still.columns)
    }

    public var searchless: PartFace {
        var face = self
        face.sections = sections.searchless
        return face
    }
}

extension [PartFace.Section] {
    public var searchless: Self {
        compactMap { section in
            var left = section
            left.rows.removeAll { ["search-field", "search", "refresh"].contains($0.id) }
            return left.rows.isEmpty && !section.rows.isEmpty ? nil : left
        }
    }
}

extension PartFace.Row {
    fileprivate var pictured: Self {
        var row = self
        (row.value, row.tone, row.meter, row.running) = (nil, nil, nil, nil)
        row.rows = rows?.map(\.pictured)
        return row
    }
}

extension PartFace.Block {
    fileprivate var isOnlyWords: Bool {
        text != nil && chart == nil && canvas == nil && stat == nil && gauge == nil && table == nil && timeline == nil && view == nil
    }
}
