import Foundation
// Blueprint: | `PartFace+Ask.swift` | `PartFace.Ask`: a thing on a face (a row's button, a canvas item) whose tap is the user's word to the agent, its bound `page.ask` call, its hold while the agent answers, its button, and where a face's asks are found |

extension PartFace {
    public struct Ask: Codable, Sendable, Equatable {
        public let label: String?
        public let tell: Value?
        public var call: Call?
        public var held: String?

        public static let action = "page.ask"
        public static let labelLimit = 40
        public static let tellLimit = 2048
        public static let canvasLimit = 40
        public static let reach = 28.0
        public static let answering = "the agent is answering"

        public init(label: String? = nil, tell: Value? = nil, call: Call? = nil, held: String? = nil) {
            self.label = label; self.tell = tell; self.call = call; self.held = held
        }

        func bound(asked: String, label: String) -> Ask {
            var args: [String: Value] = ["asked": .string(asked), "label": .string(label)]
            if let tell { args["tell"] = tell }
            var ask = self
            ask.call = Call(Self.action, args)
            return ask
        }

        public func button(on door: String) -> Action {
            Action(id: Self.action, label: label ?? "Ask", role: .primary, doors: ["mac"], call: call,
                   unavailable: held ?? (door != "mac" ? "Runs on your Mac" : call == nil ? "This page carries no asks" : nil))
        }
    }

    public struct Asked: Sendable, Equatable {
        public let place: String
        public let label: String
        public let held: Bool
    }

    public func bindingAsks() -> PartFace {
        mappingAsks { ask, asked, label in ask = ask.bound(asked: asked, label: label) }
    }

    public func holdingAsks(_ reason: String?) -> PartFace {
        mappingAsks { ask, _, _ in ask.held = reason }
    }

    public func ask(at holder: String, calling call: Call) -> Ask? {
        for section in sections {
            if let row = section.allRows.first(where: { $0.id == holder && $0.ask?.call == call }) { return row.ask }
            if let block = section.block, block.key == holder,
               let item = block.canvas?.flat.first(where: { $0.ask?.call == call }) { return item.ask }
        }
        return nil
    }

    public var asked: [Asked] {
        sections.flatMap { section -> [Asked] in
            let rows = section.allRows.compactMap { row in
                row.ask.map { Asked(place: "row " + row.id, label: $0.label ?? row.title, held: $0.held != nil) }
            }
            guard let block = section.block, let canvas = block.canvas else { return rows }
            return rows + canvas.flat.compactMap { item in
                guard let ask = item.ask, let asked = item.asked else { return nil }
                return Asked(place: "canvas " + block.key + " item " + asked, label: item.askLabel, held: ask.held != nil)
            }
        }
    }

    private func mappingAsks(_ change: (inout Ask, _ asked: String, _ label: String) -> Void) -> PartFace {
        var face = self
        face.sections = sections.map { section in
            var section = section
            section.rows = section.rows.map { row($0, change) }
            if var block = section.block, let canvas = block.canvas, canvas.asking {
                block.canvas = Canvas(width: canvas.width, height: canvas.height, items: canvas.items.map { item($0, change) },
                                      stretch: canvas.stretch)
                section.block = block
            }
            return section
        }
        return face
    }

    private func row(_ row: Row, _ change: (inout Ask, String, String) -> Void) -> Row {
        var row = row
        row.rows = row.rows?.map { self.row($0, change) }
        if var ask = row.ask {
            change(&ask, row.id, ask.label ?? row.title)
            row.ask = ask
        }
        return row
    }

    private func item(_ item: Canvas.Item, _ change: (inout Ask, String, String) -> Void) -> Canvas.Item {
        var item = item
        item.items = item.items?.map { self.item($0, change) }
        if var ask = item.ask, let asked = item.asked {
            change(&ask, asked, item.askLabel)
            item.ask = ask
        }
        return item
    }
}

extension PartFace.Canvas {
    public var asking: Bool { flat.contains { $0.ask != nil } }

    var shown: [Item] { asking ? items.map { $0.shown(dimmed: false) } : items }
}

extension PartFace.Canvas.Item {
    var asked: String? { ask == nil ? nil : id ?? label ?? text }
    var askLabel: String { ask?.label ?? label ?? text ?? asked ?? kind }

    fileprivate func shown(dimmed: Bool) -> Self {
        var item = self
        let dims = !dimmed && ask?.held != nil
        if dims { item.opacity = (opacity ?? 1) * 0.4 }
        item.items = items?.map { $0.shown(dimmed: dimmed || dims) }
        return item
    }
}
