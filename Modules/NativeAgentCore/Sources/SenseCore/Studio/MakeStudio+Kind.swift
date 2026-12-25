import Foundation
import ImageIO
import NativeAgentShared
import UniformTypeIdentifiers
// Blueprint: | `MakeStudio+Kind.swift` | What a file is, from its bytes: its type, and the refusal of a file whose name promises something its bytes are not |

extension MakeStudio {
    public static let webTypes: Set = ["html", "htm", "xhtml", "svg"]
    public static let imageTypes: Set = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff"]
    public static let textTypes: Set = ["txt", "text", "md", "markdown", "csv", "tsv"]
    public static let videoTypes: Set = ["mp4", "mov", "m4v"]
    public static let modelTypes: Set = SolidScene.types

    private static let made: [String: String] = [
        "xlsx": "a real Excel file", "xlsm": "a real Excel file", "xls": "a real Excel file", "numbers": "a real Numbers file",
        "docx": "a real Word file", "doc": "a real Word file", "pages": "a real Pages file",
        "pptx": "a real PowerPoint file", "ppt": "a real PowerPoint file", "key": "a real Keynote file",
        "odt": "a real OpenDocument file", "ods": "a real OpenDocument file", "odp": "a real OpenDocument file",
        "pdf": "a real PDF", "epub": "a real EPUB file",
        "png": "a real picture", "jpg": "a real picture", "jpeg": "a real picture", "gif": "a real picture", "webp": "a real picture",
        "heic": "a real picture", "tiff": "a real picture", "tif": "a real picture", "bmp": "a real picture", "icns": "a real icon file",
        "mp4": "a real video", "mov": "a real video", "m4v": "a real video",
        "mp3": "a real sound file", "m4a": "a real sound file", "wav": "a real sound file", "aac": "a real sound file", "aiff": "a real sound file",
        "zip": "a real archive", "gz": "a real archive", "dmg": "a real disk image",
        "psd": "a real Photoshop file", "sketch": "a real Sketch file", "fig": "a real Figma file",
    ]
    private static let writable: [String: String] = [
        "xlsx": "csv", "xlsm": "csv", "xls": "csv", "numbers": "csv", "ods": "csv",
        "docx": "md", "doc": "md", "pages": "md", "pdf": "md", "odt": "md", "epub": "md",
        "pptx": "html", "ppt": "html", "key": "html", "odp": "html",
        "png": "svg", "jpg": "svg", "jpeg": "svg", "gif": "svg", "webp": "svg", "heic": "svg", "tiff": "svg", "tif": "svg", "bmp": "svg",
    ]
    private static let headLength = 4_096

    public static func fileType(_ file: URL) -> String {
        let named = file.pathExtension.lowercased()
        guard let head = try? Self.head(of: file), !head.isEmpty else { return named }
        if head.starts(with: Array("%PDF-".utf8)) { return "pdf" }
        if isWords(head) {
            guard named.isEmpty || made[named] != nil else { return named }
            let start = String(decoding: head, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if start.hasPrefix("<svg") || start.hasPrefix("<?xml") && start.contains("<svg") { return "svg" }
            return start.hasPrefix("<!doctype html") || start.hasPrefix("<html") ? "html" : "txt"
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let identifier = CGImageSourceGetType(source) as String?,
              identifier != "com.truevision.tga-image", let kind = UTType(identifier), kind.conforms(to: .image) else { return named }
        if UTType(filenameExtension: named) == kind { return named }
        return kind.preferredFilenameExtension ?? named
    }

    package static func wordsRefusal(_ name: String) -> Refusal? {
        let named = (name as NSString).pathExtension.lowercased()
        guard let needed = made[named] else { return nil }
        let instead: String
        if let source = writable[named], LeavingFormat(rawValue: named) != nil {
            instead = " Add a .\(source) piece and use make.export {ref, format:\"\(named)\"}."
        } else if ThingShape.Kind(type: named) == .document {
            instead = " Find the editor with mac.apps and save in that app."
        } else {
            instead = writable[named].map { " Give the words a .\($0) name instead." } ?? ""
        }
        return Refusal(reason: "bytes_not_the_kind", message: "\(name) needs \(needed). I couldn’t save plain text as that file.\(instead)")
    }

    static func checkBytes(of file: URL) throws {
        let name = file.lastPathComponent, named = file.pathExtension.lowercased()
        let head = try Self.head(of: file)
        if made[named] != nil, isWords(head), named != "pdf" || !head.starts(with: Array("%PDF-".utf8)), let refusal = wordsRefusal(name) { throw refusal }
        if BoardDocument.holdsElements(type: named) {
            do {
                let document = try BoardDocument(wholeWords(of: file, limit: MakePreviewFace.wordsLimit))
                if let wrong = named == BoardDocument.viewType ? document.viewFault : named == Reel.type ? Reel(document).fault : nil { throw BoardDocument.Unreadable(message: wrong) }
            } catch {
                throw Refusal(reason: "board_unreadable", message: """
                    \(name) is not a \(named == Reel.type ? "film" : named): \(error.localizedDescription) Nothing was written.
                    """)
            }
        } else if let delimiter = SheetTable.delimiter(type: named) {
            guard !SheetTable(try wholeWords(of: file, limit: SheetTable.readLimit), delimiter: delimiter).isCutShort else {
                throw Refusal(reason: "table_unreadable", message: """
                    \(name) is not a whole table: a quotation mark opens a cell and never closes. Nothing was written.
                    """)
            }
        }
    }

    private static func wholeWords(of file: URL, limit: Int) throws -> String {
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw CocoaError(.fileReadUnknown) }
        guard size <= limit else {
            throw Refusal(reason: "file_too_large", message: """
                \(file.lastPathComponent) is over \(limit / 1_000_000) MB, more than I can open as that kind. Nothing was written.
                """)
        }
        guard let words = String(data: try Data(contentsOf: file), encoding: .utf8) else {
            throw Refusal(reason: "words_unreadable", message: """
                \(file.lastPathComponent) is not UTF-8 text, so its words would not show. Save it as UTF-8 and add it again. Nothing was written.
                """)
        }
        return words
    }

    private static func head(of file: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try handle.read(upToCount: headLength) ?? Data()
    }

    static func isWords(_ head: Data) -> Bool {
        guard !head.contains(where: { $0 < 0x20 && ![0x09, 0x0A, 0x0C, 0x0D].contains($0) }) else { return false }
        let trimmed = head.count < headLength ? 0 : 3
        return (0...trimmed).contains { String(data: head.dropLast($0), encoding: .utf8) != nil }
    }
}
