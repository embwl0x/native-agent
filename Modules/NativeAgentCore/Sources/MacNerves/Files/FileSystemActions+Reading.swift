import SenseCore
import Foundation
import CoreGraphics
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import Darwin
// Blueprint: | `FileSystemActions+Reading.swift` | Descriptor-bound UTF-8 windows and exact bytes, with what a file made to be looked at shows; the PDF and Word permissions stand before every way in; only ENOENT proves absence; metadata-only watches |
extension FileSystemActions {
    static func readPathIsDirectory(_ path: URL) throws -> Bool? {
        var info = stat()
        guard unsafe lstat(path.path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return nil }
            throw FileReadFailure(message: "Could not inspect \(path.path) (errno \(code)).", code: "read_failed")
        }
        return info.st_mode & S_IFMT == S_IFDIR
    }

    struct FileReadFailure: Error, LocalizedError {
        let message: String
        let code: String
        var errorDescription: String? { message }
    }
    package static func openRegularReadHandle(_ path: URL) throws -> FileHandle {
        let descriptor: Int32
        do { descriptor = try VerifiedPath.open(path, flags: O_RDONLY | O_NONBLOCK) }
        catch let failure as VerifiedPath.Failure {
            throw FileReadFailure(message: "Could not open file: \(failure.message)", code: failure.code)
        }
        var metadata = stat()
        guard unsafe fstat(descriptor, &metadata) == 0 else {
            close(descriptor)
            throw FileReadFailure(message: "Could not inspect opened file.", code: "read_failed")
        }
        guard metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            close(descriptor)
            throw FileReadFailure(
                message: "File reads support regular files only; pipes, devices and sockets cannot provide file windows.", code: "unsupported_file_type")
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
    static func fileVersion(_ path: URL, _ metadata: stat) -> String {
        let fields = [path.path, String(metadata.st_dev), String(metadata.st_ino),
                      String(metadata.st_size), String(metadata.st_mtimespec.tv_sec),
                      String(metadata.st_mtimespec.tv_nsec), String(metadata.st_ctimespec.tv_sec),
                      String(metadata.st_ctimespec.tv_nsec)]
        return SHA256Hex.of(utf8: fields.joined(separator: "\0"))
    }

    static func readFileWindow(
        handle: FileHandle,
        path: URL,
        maxBytes: Int,
        offset: Int,
        expectedVersion: String,
        preserveInvalidUTF8: Bool = false,
        metadataOnly: Bool = false
    ) throws -> (data: Data, totalBytes: Int, version: String) {
        var metadata = stat()
        if unsafe fstat(handle.fileDescriptor, &metadata) == 0,
           metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
           let totalBytes = Int(exactly: metadata.st_size), totalBytes >= 0 {
            let observedVersion = fileVersion(path, metadata)
            if !expectedVersion.isEmpty && expectedVersion != observedVersion {
                throw FileReadFailure(message: "File changed since the previous window. Restart at offset 0 without version.", code: "file_changed")
            }
            guard offset <= totalBytes else {
                throw FileReadFailure(message: "offset exceeds the file size.", code: "bad_input")
            }
            if metadataOnly { return (Data(), totalBytes, observedVersion) }
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: maxBytes) ?? Data()
            if !preserveInvalidUTF8 && offset > 0 && (data.isEmpty || data.first.map { $0 & 0xC0 == 0x80 } == true) {
                let prefixCount = min(offset, 3)
                try handle.seek(toOffset: UInt64(offset - prefixCount))
                let nearby = Array(try handle.read(upToCount: prefixCount + 4) ?? Data())
                for start in 0..<min(prefixCount, nearby.count) {
                    let required: Int
                    switch nearby[start] {
                    case 0xC2...0xDF: required = 2
                    case 0xE0...0xEF: required = 3
                    case 0xF0...0xF4: required = 4
                    default: continue
                    }
                    let end = start + required
                    if end > prefixCount, end <= nearby.count,
                       String(data: Data(nearby[start..<end]), encoding: .utf8) != nil {
                        throw FileReadFailure(message: "offset starts inside a UTF-8 character. Use the returned next arguments.", code: "bad_input")
                    }
                }
            }
            var after = stat()
            guard unsafe fstat(handle.fileDescriptor, &after) == 0,
                  fileVersion(path, after) == observedVersion else {
                throw FileReadFailure(message: "File changed during the read. Restart at offset 0 without version.", code: "file_changed")
            }
            let slice = !preserveInvalidUTF8 && offset + data.count < totalBytes ? data.prefix(MacFileText.completeUTF8End(data)) : data
            if maxBytes > 0 && slice.isEmpty && !data.isEmpty {
                throw FileReadFailure(message: "max_bytes cannot hold the next UTF-8 character. Use at least 4 bytes.", code: "window_too_small")
            }
            return (slice, totalBytes, observedVersion)
        }
        throw FileReadFailure(message: "Could not establish a regular-file version for this read.", code: "unsupported_file_type")
    }
    static func windowText(_ bytes: Data) throws(FileReadFailure) -> String {
        guard let text = String(validating: bytes, as: UTF8.self) else {
            throw FileReadFailure(
                message: "This text window contains invalid UTF-8. Request files.read with raw:true to read the exact bytes as base64.",
                code: "invalid_utf8")
        }
        return text
    }
    enum ReadMaterial: Sendable {
        case member([String: JSONValue])
        case pdf(Data, Look?, Set<Int>)
        case image(CGImage)
        case raster(Data)
        case look(Admitted, Look?)
        case media(Admitted, Look?)
    }

    @concurrent package static func readFileContent(_ input: [String: JSONValue], _ ctx: ConnectorActionContext, single: Bool = true) async throws -> JSONValue {
        let pdf = input["match"]?.stringValue != nil || MacDocumentRead.fileKind(input["path"]?.stringValue ?? "") == .pdf
        let (result, retained) = await VisionKitTextRecognizer.withDocumentRequest(needed: pdf && !ctx.readOptions.metadataOnly) { reader in
            var material: [String: ReadMaterial] = [:]
            let result = await readFile(input, ctx, reader: reader, single: single) { requestedPath, value in
                material[(requestedPath as NSString).lastPathComponent] = value
            }
            return (result, material)
        }
        var material = retained
        try Task.checkCancellation()
        guard !material.isEmpty else { return result }

        func show(_ looked: [String: JSONValue], in fields: inout [String: JSONValue]) {
            fields.merge(looked) { read, _ in read }
            guard looked["look_error"] != nil, fields["content"] == nil,
                  fields["sound"]?.objectValue == nil || looked["read_mode"] == .string("look") else { return }
            fields["ok"] = .bool(false)
            fields["status"] = .string("failed")
            fields["error_code"] = fields.removeValue(forKey: "look_error")
            fields["error"] = fields.removeValue(forKey: "look")
        }

        func finish(_ result: JSONValue, with value: ReadMaterial?) async throws -> JSONValue {
            guard let value, var fields = result.objectValue, let path = fields["path"]?.stringValue else { return result }
            try Task.checkCancellation()
            switch value {
            case .member(let request):
                return try await readFileContent(request, ctx, single: false)
            case .media(let file, let look):
                let sink = ctx.readOptions.imageSink, hasRoom = sink?.round.hasRoom != false
                do { show(try await media(file, look: look, sink: hasRoom ? sink : nil), in: &fields) }
                catch let failure as FileReadFailure { return errResult(failure.message, code: failure.code, path: file.url) }
                if !hasRoom, look == nil, fields["kind"] == .string("movie"), let seconds = fields["seconds"] {
                    LocalToolImage.continuing([.object(["action": .string("files.read"), "args": .object([
                        "path": .string(path), "interval": .array([.double(0), seconds])])])], in: &fields)
                }
            case .pdf(let data, let look, let hidden):
                guard let sink = ctx.readOptions.imageSink else { return result }
                let file = URL(fileURLWithPath: path)
                show(try await seen(file, look, hiding: hidden, sink: sink) {
                    try await Sight.look(pdf: data, named: file.lastPathComponent, at: $0, area: $1, side: $2, hiding: hidden)
                }, in: &fields)
            case .raster(let bytes):
                guard let sink = ctx.readOptions.imageSink else { return result }
                show(try await seen(URL(fileURLWithPath: path), nil, sink: sink) {
                    try await Sight.look(image: bytes, at: $0, area: $1, side: $2, interval: nil, maximumPixels: LocalToolImage.sourceMaximumPixels)
                }, in: &fields)
            case .look(let file, let look):
                guard let sink = ctx.readOptions.imageSink, fields["ok"] == .bool(true) else { return result }
                show(try await seen(file.url, look, sink: sink) {
                    let sight = try await Sight.look(file.url, takes: MakeStudio.takes(of: file.url), at: $0, area: $1, side: $2, interval: look?.interval)
                    guard file.stands else {
                        throw PartCallError(code: "file_changed", message: "The file changed while it was being read, so no picture of it is shown. Read it again.")
                    }
                    return sight
                }, in: &fields)
            case .image(let image):
                do {
                    let read = try await VerifiedImageRead.recognized(image)
                    fields["content"] = .string(read.text)
                    fields["redacted"] = .bool(read.redacted)
                    fields["truncated"] = .bool(read.truncated)
                    fields["ocr"] = .string(read.status)
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    fields["ok"] = .bool(false)
                    fields["status"] = .string("failed")
                    fields["error_code"] = .string("ocr_error")
                    fields["error"] = .string(error.localizedDescription)
                }
            }
            return .object(fields)
        }

        guard var folder = result.objectValue, var files = folder["files"]?.arrayValue else {
            return try await finish(result, with: material.values.first)
        }
        var pending: [JSONValue] = []
        var provisional = 0
        defer { ctx.readOptions.imageSink?.round.include(textBytes: -provisional) }
        for index in files.indices {
            guard var row = files[index].objectValue, let file = row["result"], let name = row["name"]?.stringValue else { continue }
            let read = try await finish(file, with: material.removeValue(forKey: name))
            if let sink = ctx.readOptions.imageSink, let bytes = try? read.serialize(pretty: false).utf8.count {
                provisional += bytes
                sink.round.include(textBytes: bytes)
            }
            if let actions = LocalToolImage.pending(read) {
                pending += actions
                files[index] = .null
            } else {
                row["result"] = read
                files[index] = .object(row)
            }
        }
        folder["files"] = .array(files.filter { $0 != .null })
        LocalToolImage.continuing(pending, in: &folder)
        return .object(folder)
    }

    static func readFile(_ input: [String: JSONValue], _ ctx: ConnectorActionContext, reader: VisionKitTextRecognizer = .init(),
                         single: Bool = false, retain: ((String, ReadMaterial) -> Void)?) async -> JSONValue {
        let rawPath = input["path"]?.stringValue ?? ""
        if rawPath.isEmpty { return errResult("path is required", code: "bad_input") }
        if case .double(let value)? = input["offset"], Int(exactly: value) == nil {
            return errResult("offset must be a nonnegative whole byte count", code: "bad_input")
        }
        guard let offset = safeInt(input["offset"], default: 0), offset >= 0 else {
            return errResult("offset must be a nonnegative byte count", code: "bad_input")
        }
        switch input["version"] {
        case nil, .null?, .string?: break
        default: return errResult("version must be a string", code: "bad_input")
        }
        let expectedVersion = input["version"]?.stringValue ?? ""
        if offset > 0 && expectedVersion.isEmpty {
            return errResult("Use the previous window's next arguments, including version, to continue safely.", code: "bad_input")
        }
        let rawMb = input["max_bytes"]
        let hasExplicitMaxBytes = (rawMb ?? .null) != .null
        let reach = ctx.turn?.reach ?? .mind, mostBytes = reach.isCode ? reach.room / 2 : connectorReadFileDefaultMaxBytes
        guard let askedBytes = safeInt(rawMb, default: mostBytes) else {
            return errResult("max_bytes must be an integer, got \(jsonRepr(rawMb))", code: "bad_input")
        }
        let maxBytes = max(0, min(askedBytes, mostBytes))
        if input["tail"] == .bool(true), !ctx.readOptions.watchMetadata { return await fileExcerpt(input, ctx, reader: reader) }
        if let query = input["query"], query != .null {
            guard case .string(let text) = query else { return errResult("query must be a string", code: "bad_input") }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard offset == 0 else { return errResult("Search continues with start_line and version, not offset.", code: "bad_input") }
                return await fileExcerpt(input, ctx, reader: reader)
            }
        }
        let resolved = ctx.readOptions.watchMetadata && rawPath.hasPrefix("/") ? URL(fileURLWithPath: rawPath).standardizedFileURL
            : resolvePath(rawPath, repoRoot: ctx.repoRoot, workspaceRoot: ctx.workspaceRoot, followFinalLink: !ctx.readOptions.watchMetadata)
        let allowed = allowedRoots(ctx)
        if !allowed.isEmpty && !isWithinRoots(resolved, allowed) {
            return errResult(
                "Path '\(resolved.path)' is outside allowed sandbox roots: \(rootsRepr(allowed))",
                code: "path_not_allowed"
            )
        }
        if isSensitiveDataPath(resolved, ctx) {
            return errResult(sensitiveReadRefusal(resolved), code: "path_not_allowed")
        }
        if ctx.readOptions.watchMetadata { return watchMetadata(resolved) }
        let isDirectory: Bool
        do {
            guard let kind = try readPathIsDirectory(resolved) else {
                return errResult("File not found: \(resolved.path)", code: "file_not_found", path: resolved, pathKind: "missing")
            }
            isDirectory = kind
        } catch let failure as FileReadFailure { return errResult(failure.message, code: failure.code, path: resolved) }
        catch { return errResult(error.localizedDescription, code: "read_failed") }
        if isDirectory {
            if ctx.readOptions.metadataOnly {
                return .object(["ok": .bool(true), "path": .string(resolved.path), "bytes": .int(0)])
            }
            if (input["interval"] ?? .null) != .null {
                return errResult("interval reads one film, sound or animated GIF, and \(resolved.lastPathComponent) is a folder. Name the file.",
                                 code: "bad_input", folder: resolved.path, path: resolved, pathKind: "directory")
            }
            let pattern = input["match"]?.stringValue ?? ""
            guard !pattern.isEmpty else {
                return errResult("Not a file: \(resolved.path). Pass match (e.g. \"*.png\") to read files in this folder.", code: "bad_input",
                                 folder: resolved.path, path: resolved, pathKind: "directory")
            }
            let windowRequested = offset != 0 || !expectedVersion.isEmpty
            return await readMatching(in: resolved, pattern: pattern, input: input, ctx, reader: reader, retain: windowRequested ? nil : retain)
        }
        return await readRegularFile(resolved, rawPath: rawPath, input: input, ctx, reader: reader, single: single, retain: retain,
                                     offset: offset, expectedVersion: expectedVersion, maxBytes: maxBytes, hasExplicitMaxBytes: hasExplicitMaxBytes)
    }

    private static func watchMetadata(_ resolved: URL) -> JSONValue {
        do {
            guard let info = try VerifiedPath.entryMetadata(resolved) else {
                return errResult("File not found: \(resolved.path)", code: "file_not_found", path: resolved, pathKind: "missing")
            }
            let type = info.st_mode & S_IFMT
            if type == S_IFLNK {
                return errResult("The watched path itself is a symbolic link: \(resolved.path).", code: "path_not_allowed")
            }
            guard type == S_IFDIR || type == S_IFREG else {
                return errResult("A file watch requires a regular file or a real folder.", code: "unsupported_file_type")
            }
            return .object(["ok": .bool(true), "path": .string(resolved.path), "bytes": .int(type == S_IFDIR ? 0 : info.st_size)])
        } catch let error as VerifiedPath.Failure { return errResult(error.message, code: error.code) }
        catch { return errResult(error.localizedDescription, code: "read_failed") }
    }

    private static func readRegularFile(_ resolved: URL, rawPath: String, input: [String: JSONValue], _ ctx: ConnectorActionContext,
                                        reader: VisionKitTextRecognizer, single: Bool, retain: ((String, ReadMaterial) -> Void)?,
                                        offset: Int, expectedVersion: String, maxBytes: Int, hasExplicitMaxBytes: Bool) async -> JSONValue {
        let look: Look?
        switch Look.asked(input) {
        case .success(let asked): look = asked
        case .failure(let failure): return errResult(failure.message, code: failure.code, path: resolved)
        }
        let explicitlyRaw = input["raw"] == .bool(true)
        let lineRead = ["start_line", "max_lines", "position"].contains { (input[$0] ?? .null) != .null }
        let picture = VerifiedImageRead.isImagePath(resolved)
        let sink = readSink(input, at: resolved, ctx)
        let ordinary = !explicitlyRaw && !ctx.readOptions.metadataOnly && !hasExplicitMaxBytes && !lineRead
            && (picture || ["offset", "version"].allSatisfy { (input[$0] ?? .null) == .null })
        let kind = FileReadSourceMaterial.kind(of: resolved)
        let fileKind = MacDocumentRead.fileKind(resolved.path)
        let media = single && (kind == .sound || kind == .movie && resolved.pathExtension.lowercased() != Reel.type)
        let heard = media && !explicitlyRaw && !ctx.readOptions.metadataOnly && !lineRead && offset == 0 && expectedVersion.isEmpty
        if look?.interval != nil, !media && kind != .movie && !picture {
            return errResult("I need a film, sound or animated GIF for interval.", code: "bad_input", path: resolved)
        }
        if let refusal = readingOff(resolved, ctx) { return refusal }
        if look != nil && !(fileKind == .pdf && look?.at != nil && !explicitlyRaw && !ctx.readOptions.metadataOnly) {
            guard retain != nil, kind != nil, !explicitlyRaw, !ctx.readOptions.metadataOnly, ctx.readOptions.imageSink != nil || media && input["crop"] == nil else {
                return errResult(kind == nil ? "at and crop look at a picture, a movie, a document, a page, a 3D model or a sound's wave, and \(resolved.lastPathComponent) is none of them."
                    : "at and crop show a picture, and this call can't show one.", code: "bad_input", path: resolved)
            }
        }
        if !explicitlyRaw, picture, offset != 0 || !expectedVersion.isEmpty {
            return errResult("Image reads return pixels, not byte windows. Omit offset and version.", code: "bad_input")
        }
        if let sink, picture || retain != nil && (look != nil || !heard), !sink.round.hasRoom {
            return LocalToolImage.deferred(input, path: rawPath)
        }
        let handle: FileHandle
        do { handle = try openRegularReadHandle(resolved) }
        catch let error as FileReadFailure { return errResult(error.message, code: error.code, path: resolved) }
        catch { return errResult("could not open file", code: "read_failed") }
        if !explicitlyRaw, fileKind == .pdf || fileKind == .word {
            guard offset == 0, !hasExplicitMaxBytes else {
                return errResult("Use raw for bytes, start_line for a page or paragraph.", code: "bad_input", path: resolved)
            }
            return await Self.document(resolved, kind: fileKind, input: input, ctx: ctx, handle: handle, reader: reader, look: look,
                                 retain: lineRead && look == nil ? nil : retain)
        }
        if let retain, look != nil || heard {
            guard let file = Admitted(resolved, handle) else { return errResult("Could not inspect opened file.", code: "read_failed", path: resolved) }
            PictureRead.remember(file.version, in: ctx.turn)
            retain(rawPath, media ? .media(file, look) : .look(file, look))
            return FileReading(resolved, readMode: media ? nil : "look", bytes: media ? file.bytes : nil).read
        }
        if !explicitlyRaw, picture, !ctx.readOptions.metadataOnly {
            let bytes: Data
            do {
                let read = try pictureBytes(resolved, handle: handle)
                bytes = read.data
                PictureRead.remember(read.version, in: ctx.turn)
            } catch let failure as FileReadFailure { return errResult(failure.message, code: failure.code, path: resolved) }
            catch { return errResult(error.localizedDescription, code: "read_failed", path: resolved) }
            return VerifiedImageRead.deliver(data: bytes, name: resolved.lastPathComponent, sink: sink,
                sequence: retain.map { keep in
                    {
                        keep(rawPath, .raster(bytes))
                        return FileReading(resolved, readMode: "look").read
                    }
                },
                readText: ordinary ? retain.map { keep in
                    { image, metadata in
                        keep(rawPath, .image(image))
                        return .object(metadata.merging(["ok": .bool(true), "path": .string(resolved.path), "read_mode": .string("ocr")]) { _, new in new })
                    }
                } : nil)
        }
        let binary: Bool
        do {
            if ctx.readOptions.metadataOnly || (explicitlyRaw && !lineRead) { binary = false }
            else { binary = try FileReadSourceMaterial.isBinary(handle: handle) }
        }
        catch { return errResult("could not classify file: \(error.localizedDescription)", code: "read_failed") }
        let document = kind == .document
        let wordsCall: JSONValue = .object(["tool": .string("app"), "input": .object([
            "action": .string(document ? "mac.go" : "sense.make"),
            "args": .object(document ? ["name": .string(resolved.path)]
                : ["place": .string(resolved.path), "show": .string("material")])])])
        if ordinary, let retain, let kind, kind != .picture, kind != .sound, ctx.readOptions.imageSink != nil {
            guard let admitted = Admitted(resolved, handle) else { return errResult("Could not inspect opened file.", code: "read_failed", path: resolved) }
            PictureRead.remember(admitted.version, in: ctx.turn)
            retain(rawPath, .look(admitted, nil))
            if binary {
                var reading = FileReading(resolved, readMode: kind.rawValue)
                if document {
                    reading.textMissing = "Preview only. Use mac.look if open. mac.go opens the file in its app."
                    reading.nextCall = wordsCall
                }
                return reading.read
            }
        }
        if !explicitlyRaw, !ctx.readOptions.metadataOnly, binary {
            var refusal: [String: JSONValue] = ["ok": .bool(false), "error_code": .string("binary_file"),
                "path": .string(resolved.path),
                "error": .string(document
                    ? "\(resolved.lastPathComponent) has no plain text here. Use mac.look if open. mac.go opens the file in its app."
                    : """
                        \(resolved.lastPathComponent) is binary, not text; nothing was read. Grow a sense with sense.make to understand this kind \
                        through ordinary files.read from then on. Pass raw:true for its bytes as base64.
                        """)]
            refusal["next_call"] = wordsCall
            return .object(refusal)
        }
        if lineRead {
            guard offset == 0, !(explicitlyRaw && binary) else {
                return errResult("start_line, max_lines and position read lines of text; offset and raw bytes of a binary file are byte-mode.", code: "bad_input")
            }
            return await fileExcerpt(input, ctx, reader: reader)
        }
        return byteWindow(handle, at: resolved, rawPath: rawPath, offset: offset, maxBytes: maxBytes, expectedVersion: expectedVersion,
                          explicitlyRaw: explicitlyRaw, metadataOnly: ctx.readOptions.metadataOnly)
    }

    private static func byteWindow(_ handle: FileHandle, at resolved: URL, rawPath: String, offset: Int, maxBytes: Int,
                                   expectedVersion: String, explicitlyRaw: Bool, metadataOnly: Bool) -> JSONValue {
        let window: (data: Data, totalBytes: Int, version: String)
        do {
            window = try readFileWindow(
                handle: handle, path: resolved, maxBytes: maxBytes,
                offset: offset, expectedVersion: expectedVersion, preserveInvalidUTF8: explicitlyRaw, metadataOnly: metadataOnly
            )
        } catch let error as FileReadFailure {
            return errResult(error.message, code: error.code, path: resolved)
        } catch {
            return errResult("could not read file: \(error.localizedDescription)", code: "read_failed")
        }
        if metadataOnly {
            return .object(["ok": .bool(true), "path": .string(resolved.path), "bytes": .int(Int64(window.totalBytes))])
        }
        let content: String
        if explicitlyRaw {
            content = window.data.base64EncodedString()
        } else {
            let text: String
            do { text = try windowText(window.data) }
            catch { return errResult(error.message, code: error.code, path: resolved) }
            if offset + window.data.count < window.totalBytes, let newline = text.unicodeScalars.lastIndex(of: "\n") {
                content = String(text.unicodeScalars[...newline])
            } else { content = text }
        }
        let returnedBytes = explicitlyRaw ? window.data.count : content.utf8.count
        let nextOffset = offset + returnedBytes
        let hasMore = nextOffset < window.totalBytes
        var reading = FileReading(resolved, readMode: "bytes", bytes: Int64(window.totalBytes))
        reading.content = content
        reading.offset = offset
        reading.maxBytes = maxBytes
        reading.returnedBytes = returnedBytes
        reading.truncated = hasMore
        reading.hasMore = hasMore
        reading.version = window.version
        if explicitlyRaw { reading.encoding = "base64" }
        if offset == 0, !hasMore { reading.contentSha256 = SHA256Hex.of(window.data) }
        if hasMore {
            var next: [String: JSONValue] = [
                "path": .string(rawPath), "offset": .int(Int64(nextOffset)),
                "max_bytes": .int(Int64(max(4, maxBytes))), "version": .string(window.version),
            ]
            if explicitlyRaw { next["raw"] = .bool(true) }
            reading.next = .object(next)
        }
        return reading.read
    }
    static func readingOff(_ file: URL, _ ctx: ConnectorActionContext) -> JSONValue? {
        guard !ctx.readOptions.metadataOnly else { return nil }
        do {
            if let off = try MacDocumentRead.disabled(MacDocumentRead.fileKind(file.path), root: ctx.dataRoot ?? PersistenceCore.defaultDataRoot()) {
                return errResult(off.words, code: off.code, path: file)
            }
            return nil
        } catch { return errResult(error.localizedDescription, code: "trust_policy_unavailable", path: file) }
    }
    static let folderReadLimit = 8
    static func folderFileNames(in folder: URL, pattern: String) -> Result<[String], FileReadFailure> {
        do { return .success(try folderInventory(folder, pattern: pattern).names) }
        catch { return .failure(error) }
    }
    private static func readSink(_ input: [String: JSONValue], at file: URL, _ ctx: ConnectorActionContext) -> LocalToolImage.Sink? {
        guard let sink = ctx.readOptions.imageSink, !ctx.readOptions.metadataOnly else { return nil }
        return LocalToolImage.readMayDraw(input, resolved: file, takesImages: sink.takesImages) ? sink : nil
    }

    private static func readMatching(
        in folder: URL, pattern: String, input: [String: JSONValue], _ ctx: ConnectorActionContext, reader: VisionKitTextRecognizer = .init(), retain: ((String, ReadMaterial) -> Void)?
    ) async -> JSONValue {
        let names: [String]
        switch folderFileNames(in: folder, pattern: pattern) {
        case .success(let found): names = found
        case .failure(let failure): return errResult(failure.message, code: failure.code, path: failure.code == "file_not_found" ? folder : nil)
        }
        var single = input
        single["match"] = nil; single["offset"] = nil; single["version"] = nil
        var files: [FileReading.Member] = []
        var other = 0
        for name in names {
            let path = folder.appendingPathComponent(name)
            single["path"] = .string(path.path)
            if let retain, readSink(single, at: path, ctx) != nil {
                retain(path.path, .member(single))
                files.append(.init(name: name, result: .object(["path": .string(path.path)])))
            } else {
                other += 1
                if other > folderReadLimit { continue }
                files.append(.init(name: name, result: await readFile(single, ctx, reader: reader, retain: retain)))
            }
        }
        var reading = FileReading(folder)
        reading.match = pattern
        reading.matched = names.count
        reading.files = files
        if other > folderReadLimit {
            reading.omitted = other - folderReadLimit
            reading.note = "\(other - folderReadLimit) more files matched. Narrow match to read them."
        }
        return reading.read
    }
}
