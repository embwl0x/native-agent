import SwiftUI
// Blueprint: | `BoardPaper.swift` | A board's colours in the light, as they are printed: one value for each named fill and line, and the palette a board is drawn on paper with |

extension BoardDocument.PaintColor {
    public var paperFill: UInt32 {
        switch self {
        case .white: 0xFFFFFF
        case .green: 0xE4F2E5
        case .yellow: 0xFBF2D0
        case .purple: 0xEEE6F7
        case .blue: 0xE2ECF8
        case .peach: 0xFCE7DA
        case .ink: 0x2E3034
        }
    }

    public var paperLine: UInt32 {
        switch self {
        case .white: 0x9A9A9A
        case .green: 0x3E8E4E
        case .yellow: 0xA9841C
        case .purple: 0x7A5BB5
        case .blue: 0x3F6FB0
        case .peach: 0xC46A3C
        case .ink: Self.paperInk
        }
    }

    public static let paperInk: UInt32 = 0x1C1D20
    public static let paperOnInk: UInt32 = 0xF6F3EE
}

extension BoardPainter.Palette {
    public static var paper: BoardPainter.Palette {
        func colour(_ hex: UInt32) -> Color { Color(hex: UInt(hex)) }
        typealias Paint = BoardDocument.PaintColor
        return .init(fill: { colour((Paint(name: $0) ?? .white).paperFill) },
                     words: { name, _ in colour(Paint(name: name) == .ink ? Paint.paperOnInk : Paint.paperInk) },
                     line: { colour((Paint(name: $0) ?? .ink).paperLine) },
                     cardFill: .white, cardStroke: colour(0xD8D5CF), caption: .system(size: 11))
    }
}
