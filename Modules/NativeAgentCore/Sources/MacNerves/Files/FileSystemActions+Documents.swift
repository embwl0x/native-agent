import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FileSystemActions+Documents.swift` | The admitted document's version, places and coverage, one search position for a file or folder and the words beside a page |

extension FileSystemActions {
    private struct DocumentPosition {
        let place: Int
        let line: Int
        let version: String

        init(_ place: Int, _ line: Int, _ version: String) {
            self.place = place
            self.line = line
            self.version = version
        }

        init?(_ text: String) {
            let bits = text.split(separator: ":", omittingEmptySubsequences: false)
            guard bits.count == 4, bits[0] == "doc", let place = Int(bits[1]), place > 0, let line = Int(bits[2]),
                  line > 0, !bits[3].isEmpty else { return nil }
            self.init(place, line, String(bits[3]))
        }

        var text: String { "doc:\(place):\(line):\(version)" }
    }

    package static func documentBytes(_ file: URL, handle: FileHandle, kind: MacDocumentRead.DocumentKind,
                                      version: String = "") throws -> (data: Data, version: String) {
        let info = try readFileWindow(handle: handle, path: file, maxBytes: 0, offset: 0, expectedVersion: "", metadataOnly: true)
        let data: Data, current: String
        if info.totalBytes > MacDocumentRead.maxFileBytes {
            guard kind == .pdf else { throw MacDocumentRead.ExtractionFailure.fileTooLarge }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let copy = folder.appendingPathComponent("pages.pdf")
            guard unsafe fclonefileat(handle.fileDescriptor, AT_FDCWD, copy.path, 0) == 0 else {
                throw FileReadFailure(message: "I couldn't take a stable copy of this large PDF on this volume.", code: "read_failed")
            }
            data = try Data(contentsOf: copy, options: .alwaysMapped)
            current = info.version
        } else {
            let window = try readFileWindow(handle: handle, path: file, maxBytes: max(1, info.totalBytes), offset: 0,
                                            expectedVersion: info.version, preserveInvalidUTF8: true)
            data = window.data
            current = kind == .text ? info.version : SHA256Hex.of(data)
        }
        guard data.count == info.totalBytes else { throw CocoaError(.fileReadUnknown) }
        guard version.isEmpty || current == version else {
            throw FileReadFailure(message: "The document changed. Start again without position or version.", code: "file_changed")
        }
        _ = try readFileWindow(handle: handle, path: file, maxBytes: 0, offset: 0, expectedVersion: info.version, metadataOnly: true)
        return (data, current)
    }

    static func document(_ file: URL, kind: MacDocumentRead.DocumentKind, input: [String: JSONValue], ctx: ConnectorActionContext,
                         handle: FileHandle, reader: VisionKitTextRecognizer, look: Look? = nil, pageBytes: Int? = nil,
                         held: HeldLines? = nil,
                         retain: ((String, ReadMaterial) -> Void)? = nil) async -> JSONValue {
        let raw = input["path"]?.stringValue ?? file.path
        let token = input["position"]?.stringValue ?? "", position = DocumentPosition(token)
        let version = input["version"]?.stringValue ?? ""
        let query = input["query"]?.stringValue ?? "", asking = !query.allSatisfy(\.isWhitespace)
        let reach = ctx.turn?.reach ?? .mind
        let single = kind == .pdf && look?.at != nil
        guard token.isEmpty || (position != nil && !single && input["start_line"] == nil), version.isEmpty || position == nil || version == position?.version,
              let start = safeInt(input["start_line"], default: 1), start > 0, safeInt(input["max_lines"], default: 80) != nil else {
            return errResult("Copy the document's next arguments unchanged.", code: "bad_input", path: file)
        }
        var first = position?.place ?? start
        if single {
            guard let at = look?.at, let page = Int(exactly: at.rounded(.down)), page >= 1 else {
                return errResult("PDF pages start at 1.", code: "bad_input", path: file)
            }
            first = page
        }
        do {
            if ctx.readOptions.metadataOnly {
                let info = try readFileWindow(handle: handle, path: file, maxBytes: 0, offset: 0, expectedVersion: "", metadataOnly: true)
                return .object(["ok": .bool(true), "path": .string(file.path), "bytes": .int(Int64(info.totalBytes))])
            }
            guard let admitted = Admitted(file, handle) else { return errResult("Could not inspect document.", code: "read_failed", path: file) }
            let source = try documentBytes(file, handle: handle, kind: kind, version: position?.version ?? version)
            let read = try MacDocumentRead.passages(source.data, kind: kind, version: source.version, first: first, single: single, reader: reader, turn: ctx.turn)
            guard admitted.stands else { return errResult("The document changed while I read it.", code: "file_changed", path: file) }
            guard first <= read.total else { return errResult("That place is outside the document.", code: "bad_input", path: file) }
            var answer = FileReading(file, readMode: kind == .pdf ? "pdf" : "word")
            answer.version = read.version
            answer.redacted = !read.hidden.isEmpty
            var next = read.next.map { DocumentPosition($0, 1, read.version) }
            var last = read.parts.last?.place ?? first
            if !asking {
                let count = input["max_lines"] == nil ? Int.max : excerptLines(input, reach)
                var text = ""
                for part in read.parts {
                    let prefix = kind == .pdf ? "[page \(part.place)]\n" : "\(part.place): "
                    if !text.isEmpty && (part.place - first >= count || text.utf8.count + part.text.utf8.count + prefix.utf8.count > MacDocumentRead.maxAccumulatedChars) {
                        next = DocumentPosition(part.place, 1, read.version)
                        last = part.place - 1
                        break
                    }
                    if !text.isEmpty { text += "\n" }
                    text += prefix + part.text
                }
                if !text.isEmpty { answer.content = text }
                if kind == .pdf {
                    answer.documentPages = read.total
                    answer.pageReadings = .array(read.readings.prefix(last - first + 1).map { .string($0) })
                    let empty = read.parts.filter { $0.place <= last && $0.text.isEmpty }.map(\.place)
                    if !empty.isEmpty { answer.pagesWithoutText = empty }
                }
                if single && (retain == nil || ctx.readOptions.imageSink == nil) { answer.notShown = .string("No image output here.") }
                if let retain, ctx.readOptions.imageSink != nil {
                    PictureRead.remember(admitted.version, in: ctx.turn)
                    if kind == .pdf {
                        if single || read.next == nil {
                            retain(raw, .pdf(source.data, look, read.hidden.union(read.waiting)))
                        } else { answer.notShown = .string("Read a page with at to see it.") }
                    } else if !read.hidden.isEmpty {
                        answer.lookError = Sight.withheld.code
                        answer.look = Sight.withheld.message
                    } else { retain(raw, .look(admitted, look)) }
                }
            } else {
                var found = LineSearch(query, limit: excerptLines(input, reach), room: pageBytes ?? reach.bytes(excerptPageBytes))
                search: for part in read.parts {
                    try Task.checkCancellation()
                    if read.waiting.contains(part.place) {
                        next = DocumentPosition(part.place, 1, read.version)
                        last = part.place - 1
                        break
                    }
                    for (offset, words) in part.text.components(separatedBy: "\n").enumerated() {
                        let line = offset + 1
                        if part.place == first, line < (position?.line ?? 1) { continue }
                        try found.read(.init(line: kind == .word ? part.place : line, text: words,
                            page: kind == .pdf ? part.place : nil, paragraph: kind == .word ? part.place : nil, total: read.total))
                        if found.resume != nil { break search }
                    }
                }
                guard admitted.stands else { return errResult("The document changed while I searched it.", code: "file_changed", path: file) }
                if let record = found.resume?.record {
                    last = record.page ?? record.line
                    next = DocumentPosition(last, kind == .word ? 1 : record.line, read.version)
                }
                answer.query = query
                answer.records = found.records
                answer.matchingLines = found.records.count
                try await found.suggest(in: &answer, ctx.readOptions.search, held: held)
            }
            let unread = read.unread.filter { $0 <= last }
            let partial = next != nil || !unread.isEmpty || !read.hidden.isEmpty
            var coverage: [String: JSONValue] = ["unit": .string(read.unit), "from": .int(Int64(first)), "through": .int(Int64(last)),
                "total": .int(Int64(read.total)), "complete": .bool(!partial && (single || (first == 1 && position == nil)))]
            if !unread.isEmpty { coverage["unread"] = .array(unread.map { .int(Int64($0)) }) }
            let gaps = read.gaps.filter { $0.key <= last }.map { (String($0.key), JSONValue.string($0.value)) }
            if !gaps.isEmpty { coverage["gaps"] = .object(Dictionary(uniqueKeysWithValues: gaps)) }
            if !read.hidden.isEmpty { coverage["redacted"] = .bool(true) }
            if let next { coverage["resume_at"] = .int(Int64(next.place)) }
            if kind == .pdf { answer.incompleteFromPage = unread.first ?? next?.place }
            answer.coverage = .object(coverage)
            answer.hasMore = next != nil
            answer.truncated = partial
            if let next {
                answer.position = next.text
                var args: [String: JSONValue] = ["path": .string(raw), "position": .string(next.text)]
                if asking { args["query"] = .string(query) }
                args["max_lines"] = input["max_lines"]
                answer.next = .object(args)
            }
            return told(answer, status: partial ? "partial" : "ok", ["ok": .bool(true)])
        } catch is CancellationError { return errResult("The document read stopped.", code: "cancelled") }
        catch let failure as MacDocumentRead.ExtractionFailure {
            return errResult(MacDocumentRead.words(for: failure, path: file.path), code: failure.rawValue, path: file)
        } catch let failure as FileReadFailure { return errResult(failure.message, code: failure.code, path: file) }
        catch { return errResult(error.localizedDescription, code: "read_failed", path: file) }
    }
}
