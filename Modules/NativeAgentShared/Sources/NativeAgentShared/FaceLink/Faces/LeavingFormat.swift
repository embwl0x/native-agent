import Foundation
// Blueprint: | `LeavingFormat.swift` | The files others open that a made piece can be written as, and which of them each kind of piece can be |

public enum LeavingFormat: String, CaseIterable, Sendable {
    case xlsx, csv, docx, pdf, png, mp4

    private enum Piece: String, CaseIterable {
        case rows, document, page, film, drawing = "board/table/picture"

        var formats: [LeavingFormat] {
            switch self {
            case .rows: [.xlsx, .csv]
            case .document: [.docx, .pdf]
            case .page: [.pdf]
            case .film: [.mp4]
            case .drawing: [.pdf, .png]
            }
        }
    }

    public static let names = allCases.map(\.rawValue)
    public static let guide = Piece.allCases.map { $0.rawValue + " " + $0.formats.map(\.rawValue).joined(separator: "/") }.joined(separator: ", ")

    public static func formats(type: String, picture: Bool) -> [LeavingFormat] {
        if type == Reel.type { return Piece.film.formats }
        if SheetTable.delimiter(type: type) != nil || type == BoardDocument.viewType { return Piece.rows.formats }
        if BoardDocument.isBoard(type: type) || picture { return Piece.drawing.formats }
        if ThingShape.Kind(type: type) == .page { return Piece.page.formats }
        return ["md", "markdown", "txt", "text"].contains(type) ? Piece.document.formats : []
    }
}
