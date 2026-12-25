import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MakeStudio+Name.swift` | A Make piece's one name, the same for all its versions and everyone who names it: the title written in it, else the file name it was given, else the first few words it was asked for with, else its kind and day |

extension MakeStudio {
    public func name(_ meta: Meta) -> String {
        Self.name(meta) { version in
            let file = url(meta.ref, version), type = Self.fileType(file)
            return Measure(type: type, title: Self.ownTitle(file, type: type))
        }
    }

    package typealias Describes = (Meta, Version) -> (name: String, type: String)

    package func described(_ meta: Meta, _ version: Version) -> (name: String, type: String) {
        (name(meta), Self.fileType(url(meta.ref, version)))
    }

    public static func name(_ meta: Meta, measure: (Version) -> Measure) -> String {
        if meta.ref == tableRef { return "The table" }
        for version in meta.versions.reversed() {
            if let own = measure(version).title {
                let title = PartFace.oneLine(NativeAppSecretRedactor.redactText(own), limit: 80)
                if !title.isEmpty { return title }
            }
        }
        for version in meta.versions.reversed() {
            if let given = version.filename.flatMap({ givenName($0, ref: meta.ref) }) {
                return PartFace.oneLine(NativeAppSecretRedactor.redactText(given), limit: 80)
            }
        }
        for version in meta.versions {
            if let asked = version.prompt.map(NativeAppSecretRedactor.redactText).flatMap(fewWords) { return asked }
        }
        guard let first = meta.all.first else { return "Piece" }
        let what = kindWord(type: measure(meta.versions.last ?? first).type)
        guard let made = NativeTimestampFormat.parseISO8601(first.created) else { return what }
        return what + " from " + made.formatted(.dateTime.day().month(.wide))
    }

    public static func kindWord(type: String) -> String {
        BoardDocument.isBoard(type: type) ? "Whiteboard" : type == BoardDocument.viewType ? "View" : type == Reel.type ? "Film" : SheetTable.delimiter(type: type) != nil ? "Table"
            : imageTypes.contains(type) || type == "svg" ? "Picture" : videoTypes.contains(type) ? "Video" : ThingShape.Kind(type: type) == .sound ? "Sound" : modelTypes.contains(type) ? "Model"
            : webTypes.contains(type) ? "Page" : textTypes.contains(type) || type == "pdf" ? "Document" : "File"
    }

    private static func givenName(_ filename: String, ref: String) -> String? {
        let name = filename as NSString
        let stem = name.deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines), low = stem.lowercased()
        guard !stem.isEmpty, low != ref, low != name.pathExtension.lowercased(),
              !["image", "picture", "untitled", "index", "output", "file", "document", "page", "board", "table", "sheet", "film", "reel"].contains(low),
              low.range(of: #"^v\d+$"#, options: .regularExpression) == nil,
              low.range(of: #"^[0-9a-f]{8}[0-9a-f-]*(-\d+)?$"#, options: .regularExpression) == nil else { return nil }
        guard !stem.contains(where: \.isWhitespace) else { return stem }
        let spaced = stem.split(whereSeparator: { $0 == "-" || $0 == "_" }).joined(separator: " ")
        return spaced.isEmpty ? nil : spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    private static func fewWords(_ prompt: String) -> String? {
        let words = prompt.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        let few = words.prefix(6).joined(separator: " ")
        guard words.count > 6 || few.count > 60 else { return few }
        return few.prefix(60).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }
}
