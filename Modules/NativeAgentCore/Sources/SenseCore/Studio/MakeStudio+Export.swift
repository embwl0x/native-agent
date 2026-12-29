import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MakeStudio+Export.swift` | One version of a piece leaving Make: cloned byte for byte at any size, a film as the one video its places make, or written as the file others open (rows to Excel or CSV, a view's only as that version draws them, a document with its pictures to Word or PDF, a page to PDF, a board or picture to PDF or PNG), and where it went; a file shown to the user kept as its piece's next version, the piece named or the one made before at that path, and never twice for the same bytes from the same sources |

extension MakeStudio {
    public func leave(_ ref: String, version number: Int? = nil, as format: LeavingFormat? = nil,
                      cards: [String: PartFace.Value] = [:],
                      drawn: @Sendable (Version) async throws -> [BoardDocument.Element]) async throws -> (version: Version, file: URL, left: [String], note: String?) {
        guard let meta = try showing(ref, version: number), let version = number.map(meta.made) ?? meta.versions.last else {
            throw Refusal(reason: "unknown_ref", message: "Make holds no \(ref)\(number.map { " version \($0)" } ?? ""). Nothing was written.")
        }
        let source = try checkedFile(ref, version), type = Self.fileType(source), title = ref == Self.tableRef ? "The table" : name(meta)
        let requested = format ?? (type == Reel.type ? .mp4 : nil)
        guard let format = requested, format.rawValue != type else { return (version, try out(meta, version), await picturesMissing(ref, version), nil) }
        let formats = LeavingFormat.formats(type: type, picture: type == "svg" || Self.imageTypes.contains(type))
        guard formats.contains(format) else {
            throw Refusal(reason: "no_such_format", message: """
                I can’t export \(format.rawValue). A \(Self.kindWord(type: type).lowercased()) \(formats.isEmpty ? "leaves only as its own file (leave format out)"
                    : "leaves as " + formats.map(\.rawValue).joined(separator: " or ") + ", or as its own file (leave format out)"). Nothing was written.
                """)
        }
        var behind: [String] = [], destination = outFolder(ref, version)
        let bytes: Data
        switch format {
        case .mp4:
            let film = try await leaving(meta, version)
            return (version, try KeptCopy.clone(film, named: film.lastPathComponent, in: outFolder(ref, version)), [], nil)
        case .xlsx, .csv:
            let rows = try await self.rows(meta, version, drawn: drawn)
            bytes = format == .xlsx ? try SheetFile.xlsx(rows, name: title) : try Self.commas(rows)
        case .docx, .pdf, .png:
            if BoardDocument.isBoard(type: type) {
                bytes = try await CanvasFile.board(board(ref, version), cards: cards, table: ref == Self.tableRef, title: title, png: format == .png)
            } else if Form(type: type) == .words {
                let text = try words(ref, version, form: .words), markdown = ["md", "markdown"].contains(type)
                if markdown, version.pictures == nil,
                   DocumentPicture.addresses(text).contains(where: { $0.hasPrefix("piece:") && !$0.contains("@") }) {
                    if let copy = try priorExport(in: destination, as: format) {
                        return (version, copy, [], "I used the kept export. The original drawing and any omissions are unknown.")
                    }
                    destination.appendPathComponent("unbound", isDirectory: true)
                }
                (bytes, behind) = try await DocumentFile.written(text, markdown: markdown, title: title, word: format == .docx,
                    unbound: version.pictures == nil) { picture($0, in: meta, version) }
            } else if ThingShape.Kind(type: type) == .page {
                bytes = try await PagePrint.pdf(source, folder: folder(ref), title: title)
            } else { bytes = try CanvasFile.picture(source, title: title, png: format == .png) }
        }
        return (version, try KeptCopy.write(bytes, named: FaceMakeVersion.fileName(title, type: format.rawValue), in: destination), behind, nil)
    }

    private func priorExport(in folder: URL, as format: LeavingFormat) throws -> URL? {
        let files = FileManager.default
        let entries: [URL]
        do { entries = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        var found: URL?
        for entry in entries where entry.lastPathComponent.count == 32 && entry.lastPathComponent.allSatisfy(\.isHexDigit) {
            guard try SenseSandboxProfile.containsResolved(entry, roots: [folder]) else { continue }
            for copy in try files.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) where copy.pathExtension == format.rawValue {
                guard try SenseSandboxProfile.containsResolved(copy, roots: [entry]), KeptCopy.stands(copy) else { continue }
                if let found, found.deletingLastPathComponent() != entry { return nil }
                found = copy
            }
        }
        return found
    }

    func outFolder(_ ref: String, _ version: Version) -> URL {
        folder(ref).appendingPathComponent("out", isDirectory: true).appendingPathComponent("v\(version.n)", isDirectory: true)
    }

    private func out(_ meta: Meta, _ version: Version) throws -> URL {
        let file = try checkedFile(meta.ref, version), title = meta.ref == Self.tableRef ? "The table" : name(meta)
        return try KeptCopy.clone(file, named: FaceMakeVersion.fileName(title, type: Self.fileType(file)), in: outFolder(meta.ref, version))
    }

    package func shelve(_ whole: URL, from file: URL, as ref: String? = nil, with coming: Coming = .init(), basis: (String) -> Basis = { _ in .anew },
                        keeping: Chosen, adding reason: Reason?) throws -> (ref: String, version: Int, file: URL)? {
        var coming = coming
        coming.origin = file
        let made: (ref: String, version: Version)
        let found = try ref == nil ? standing(file, holding: whole) : nil
        let laid = try found.flatMap { found in
            try CredentialFileLock.withLock(root) { () throws -> Version? in
                guard var held = try readMeta(found.ref), let current = held.made(found.version.n) else { return nil }
                if file.standardizedFileURL == url(found.ref, found.version).standardizedFileURL, coming.sources.isEmpty {
                    try stand(current.n, in: &held)
                    return current
                }
                let bound = binding(whole, coming, in: held)
                guard bound.pictures == current.pictures else { return nil }
                try stand(current.n, in: &held)
                return try lay(bound, on: current.n, of: &held)
            }
        }
        if let found, let laid { made = (found.ref, laid) } else {
            let into = try ref ?? found?.ref ?? next(after: file, type: Self.fileType(file))
            guard into != nil || reason != nil else { return nil }
            let added = try add(whole, ref: into, coming: coming, reason: reason, basis: into.map(basis) ?? .anew, keeping: keeping)
            made = (added.ref, added.version)
        }
        guard let meta = try readMeta(made.ref) else { return nil }
        return (made.ref, made.version.n, try out(meta, made.version))
    }

    package func went(_ file: URL) {
        guard let left = exported(file) else { return }
        landed(left.ref, version: left.version, .attached)
    }

    private func standing(_ file: URL, holding whole: URL) throws -> (ref: String, version: Version)? {
        if let made = try piece(at: file) { return made }
        if let made = try lastMade(at: file) {
            for version in [made.meta.versions.last, made.version].compactMap(\.self) where holds(made.meta.ref, version, whole) { return (made.meta.ref, version) }
            return nil
        }
        for ref in try shelfRefs() ?? [] where ref != Self.tableRef {
            guard let newest = try? readMeta(ref)?.versions.last, newest.filename == file.lastPathComponent, holds(ref, newest, whole) else { continue }
            return (ref, newest)
        }
        return nil
    }

    private static func quotedCell(_ words: String) -> String {
        words.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) ? "\"" + words.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : words
    }

    private static func commas(_ rows: [SheetFile.Row]) throws -> Data {
        let size = rows.reduce(0) { $0 + $1.width + $1.cells.reduce(0) { $0 + $1.value.utf8.count } }
        guard size <= SheetTable.readLimit else {
            throw Refusal(reason: "too_large_for_csv", message: "Written as CSV this comes to over \(SheetTable.readLimit / 1_000_000) MB. Nothing was written.")
        }
        var words = ""
        for row in rows {
            var column = 0
            for cell in row.cells {
                words += String(repeating: ",", count: cell.column - column) + quotedCell(cell.value)
                column = cell.column
            }
            words += String(repeating: ",", count: max(0, row.width - 1 - column)) + "\n"
        }
        return Data(words.utf8)
    }

    private func rows(_ meta: Meta, _ version: Version, drawn: @Sendable (Version) async throws -> [BoardDocument.Element]) async throws -> [SheetFile.Row] {
        let document = try contents(meta, version).document
        func said(_ value: PartFace.Value?) -> String { value.map { $0.stringValue ?? ($0 == .null ? "" : $0.text) } ?? "" }
        guard document.view != nil else {
            return document.elements.filter { $0.type == "row" }.map { SheetFile.Row($0.fields["cells"]?.items?.map(said) ?? []) }
        }
        let rows = try await drawn(version)
        guard !rows.isEmpty else {
            throw Refusal(reason: "no_rows", message: "This view draws no rows, no table and no named amounts, so there is nothing to write as a table. Nothing was written.")
        }
        var places: [String: Int] = [:], names: [String] = []
        for row in rows {
            for name in (row.fields["cells"]?.members ?? [:]).keys.sorted() where places[name] == nil {
                places[name] = names.count
                names.append(name)
            }
        }
        let facts = ["title", "value", "detail", "section"].filter { fact in rows.contains { $0.fields[fact] != nil } }
        return [SheetFile.Row(facts.map(\.capitalized) + names)] + rows.map { row in
            var cells = facts.enumerated().map { (column: $0.offset, value: said(row.fields[$0.element])) }
            cells += (row.fields["cells"]?.members ?? [:]).compactMap { name, value in places[name].map { (column: facts.count + $0, value: said(value)) } }
                .sorted { $0.column < $1.column }
            return SheetFile.Row(width: facts.count + names.count, cells: cells.filter { !$0.value.isEmpty })
        }
    }

    public static func exportDestination(projectPath: String?, name: String) -> (project: URL?, target: URL?) {
        let project = projectPath.flatMap { path -> URL? in
            var isDirectory: ObjCBool = false
            return unsafe FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
                ? URL(fileURLWithPath: path, isDirectory: true) : nil
        }
        let target = project?.appendingPathComponent(name)
        return (project, target.flatMap { FileManager.default.fileExists(atPath: $0.path) ? nil : $0 })
    }

    public enum ExportResult: Sendable {
        case saved(URL)
        case unconfirmed(URL, String)
    }

    public static func export(_ file: URL, to target: URL) throws -> ExportResult {
        func identity(_ url: URL) throws -> (system: NSNumber, file: NSNumber)? {
            let attributes: [FileAttributeKey: Any]
            do { attributes = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path) }
            catch CocoaError.fileReadNoSuchFile { return nil }
            guard let system = attributes[.systemNumber] as? NSNumber,
                  let file = attributes[.systemFileNumber] as? NSNumber else {
                throw Refusal(reason: "export_identity_unavailable", message: "I couldn't tell which file is at \(url.path). Nothing was saved.")
            }
            return (system, file)
        }
        guard let source = try identity(file) else {
            throw Refusal(reason: "export_source_unavailable", message: "This piece's own file is missing. Nothing was saved.")
        }
        if let existing = try identity(target), existing.system == source.system, existing.file == source.file {
            throw Refusal(reason: "export_is_source", message: "That is the piece's own file in Make. Pick another place; nothing was saved.")
        }
        let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let coming = staging.appendingPathComponent(target.lastPathComponent)
        try FileManager.default.copyItem(at: file.resolvingSymlinksInPath(), to: coming)
        do {
            if try identity(target) == nil { try FileManager.default.moveItem(at: coming, to: target) }
            else { _ = try FileManager.default.replaceItemAt(target, withItemAt: coming) }
        }
        catch { return .unconfirmed(target, error.localizedDescription) }
        return .saved(target)
    }
}
