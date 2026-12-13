import CoreFoundation
import Foundation
import PersistenceCore
import SenseCore
import UniformTypeIdentifiers
// Blueprint: | `PartMIMERead.swift` | `PartMIMERead`: pure saved-message reader behind `files.mime` and the native attachment save |

package enum PartMIMERead {
    package struct Part: Sendable {
        package let part: String
        package let type: String
        package let charset: String?
        package let disposition: String?
        package let filename: String?
        package let data: Data?
        package let text: String?
        package var byteCount: Int64? = nil
        package var attachmentIndex: Int64? = nil
        package var bodyGroup: String? = nil
        package var unreadableForward = false
    }

    package static func read(_ url: URL, maxTextBytes: Int, readPaths: [String], permissions: Set<PartReachGrant>, dataRoot: URL) throws -> JSONValue {
        var skipped: [JSONValue] = []
        let message = try message(url, loadAttachments: false) { directory in
            do { return try PartFileReads.admitted(.string(directory.path), readPaths: readPaths, permissions: permissions, dataRoot: dataRoot) }
            catch let error as SenseFailure { skipped.append(.object(["path": .string(directory.path), "error": .string(error.code)])); return nil }
        }
        var budget = max(0, maxTextBytes), partial = false
        let parts: [JSONValue] = try message.parts.map { part in
            try Task.checkCancellation()
            var fields: [String: JSONValue] = ["part": .string(part.part), "type": .string(part.type),
                                               "bytes": (part.byteCount ?? part.data.map { Int64($0.count) }).map(JSONValue.int) ?? .null]
            if let charset = part.charset { fields["charset"] = .string(charset) }
            if let disposition = part.disposition { fields["disposition"] = .string(disposition) }
            if let filename = part.filename { fields["filename"] = .string(filename) }
            if let index = part.attachmentIndex { fields["index"] = .int(index) }
            if let group = part.bodyGroup { fields["body_group"] = .string(group) }
            if part.unreadableForward { partial = true }
            if let text = part.text {
                var cut = text.startIndex, used = 0
                for (offset, index) in text.indices.enumerated() {
                    if offset.isMultiple(of: 4096) { try Task.checkCancellation() }
                    let size = text[index].utf8.count
                    if used + size > budget { break }
                    used += size
                    cut = text.index(after: index)
                }
                if cut < text.endIndex { partial = true }
                fields["text"] = .string(String(text[..<cut]))
                budget -= used
            }
            return .object(fields)
        }
        return .object(["headers": .object(message.headers.mapValues(JSONValue.string)), "parts": .array(parts), "partial": .bool(partial),
                        "skipped_directories": .array(skipped)])
    }

    package static func message(_ url: URL, loadAttachments: Bool, admit: (URL) throws -> URL? = { $0.resolvingSymlinksInPath() }) throws
        -> (headers: [String: String], parts: [Part]) {
        let data = try Data(contentsOf: url)
        let source: Data
        if url.pathExtension == "emlx" {
            guard let newline = data.firstIndex(of: 10),
                  let count = Int(String(decoding: data[..<newline], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
                  count >= 0, count <= data.count - newline - 1 else { throw failure() }
            source = data.subdata(in: (newline + 1)..<(newline + 1 + count))
        } else { source = data }
        let suffix = ".partial.emlx", name = url.lastPathComponent
        let attachmentsRoot = name.hasSuffix(suffix)
            ? url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Attachments/" + name.dropLast(suffix.count)) : nil
        var parts = try mimeParts(source, attachmentsRoot: attachmentsRoot, loadAttachments: loadAttachments, admit: admit)
        let slots = parts.indices.filter { parts[$0].filename != nil || parts[$0].disposition == "attachment" }
        let ordered = slots.filter { parts[$0].bodyGroup == nil } + slots.filter { parts[$0].bodyGroup != nil }
        for (offset, slot) in ordered.enumerated() { parts[slot].attachmentIndex = Int64(offset + 1) }
        if let root = attachmentsRoot, let root = try admit(root) {
            let folders = try ifPresent {
                try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            } ?? []
            for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let number = folder.lastPathComponent
                guard let folder = try admit(folder), try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
                guard NativeAgentWorkspaceRoot.relativePath(folder.resolvingSymlinksInPath().path,
                    under: root.resolvingSymlinksInPath().path)?.isEmpty == false else { throw failure() }
                let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                let unnamed = parts.indices.filter { parts[$0].part == number && parts[$0].filename == nil && parts[$0].disposition == "attachment" }
                for item in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let filename = item.lastPathComponent
                    let exact = parts.firstIndex { $0.part == number && $0.filename == filename }
                    if let exact, parts[exact].byteCount != nil { continue }
                    guard let file = try admit(item) else { continue }
                    try requireInside(file, root: root)
                    let content = try attachment(file, load: loadAttachments)
                    let index = exact ?? (files.count == 1 && unnamed.count == 1 ? unnamed[0] : nil)
                    let previous = index.map { parts[$0] }
                    let type = previous?.type ?? UTType(filenameExtension: item.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                    let part = Part(part: number, type: type, charset: nil, disposition: previous?.disposition, filename: filename,
                        data: content.data, text: nil, byteCount: content.bytes, attachmentIndex: previous?.attachmentIndex, bodyGroup: previous?.bodyGroup)
                    if let index { parts[index] = part } else { parts.append(part) }
                }
            }
        }
        return (displayHeaders(source), parts)
    }

    private static func displayHeaders(_ source: Data) -> [String: String] {
        var start = source.startIndex
        while let end = source[start...].firstIndex(of: 10) {
            if end == start || (end == start + 1 && source[start] == 13) { break }
            start = end + 1
        }
        var fields = headers(String(decoding: source[..<start], as: UTF8.self))
        fields["subject"] = fields["subject"].map { displayWords($0) }
        if let from = fields["from"], from.contains("=?"),
           let mailbox = from.wholeMatch(of: #/(?:"((?:\\.|[^"\\])*)"|([^<>,@"]+?))[ \t]*(<[^<>]+>)/#),
           let phrase = mailbox.1 ?? mailbox.2 {
            let original = mailbox.1 == nil ? String(phrase) : String(phrase).replacing(#/\\(.)/#) { String($0.1) }
            let name = displayWords(original)
            if name != original {
                let quoted = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                fields["from"] = "\"\(quoted)\" \(mailbox.3)"
            }
        }
        return fields
    }

    private static func attachment(_ file: URL, load: Bool) throws -> (data: Data?, bytes: Int64) {
        let values = try file.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size >= 0 else { throw failure() }
        return (load ? try Data(contentsOf: file) : nil, Int64(size))
    }

    private static func ifPresent<T>(_ read: () throws -> T) throws -> T? {
        do { return try read() }
        catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) { return nil }
        catch let error as POSIXError where error.code == .ENOENT { return nil }
    }

    private static func failure() -> NSError {
        NSError(domain: "PartMIMERead", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "The saved message could not be parsed: its local copy has incomplete or unsupported MIME content."])
    }

    private static func requireInside(_ file: URL, root: URL) throws {
        guard NativeAgentWorkspaceRoot.relativePath(file.resolvingSymlinksInPath().path, under: root.resolvingSymlinksInPath().path)
                .map({ !$0.isEmpty }) == true,
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw failure() }
    }

    private static func headers(_ source: String) -> [String: String] {
        let raw = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let header = String(raw.components(separatedBy: "\n\n")[0])
            .replacingOccurrences(of: #"\n[ \t]+"#, with: " ", options: .regularExpression)
        var fields: [String: String] = [:]
        for line in header.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[String(line[..<colon]).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return fields
    }

    private static func mimeParts(_ source: Data, depth: Int = 0, partNumber: String = "", forwardRoot: Bool = false, attachmentsRoot: URL?,
                                  loadAttachments: Bool, admit: (URL) throws -> URL?) throws -> [Part] {
        try Task.checkCancellation()
        guard depth < 20, let raw = String(data: source, encoding: .isoLatin1),
              let end = raw.range(of: "\r\n\r\n") ?? raw.range(of: "\n\n") else { throw failure() }
        let fields = headers(String(raw[..<end.lowerBound]))
        let type = fields["content-type"] ?? "text/plain"
        let kind = type.components(separatedBy: ";")[0].trimmingCharacters(in: .whitespaces).lowercased()
        let disposition = fields["content-disposition"].map { $0.components(separatedBy: ";")[0].trimmingCharacters(in: .whitespaces).lowercased() }
        let body = String(raw[end.upperBound...])
        let number = forwardRoot ? partNumber + ".1" : partNumber.isEmpty ? "1" : partNumber
        var declaredName = false
        func parameter(_ name: String, in field: String? = nil) -> String? {
            let field = field ?? type
            let filename = name == "filename" || name == "name"
            var values: [String: String] = [:]
            for match in field.matches(of: #/;[ \t]*([\w.*-]+)[ \t]*=[ \t]*(?:"((?:\\.|[^"\\])*)"|([^;\s]*))/#) {
                let key = match.1.lowercased()
                if !filename {
                    if key == name { return (match.2 ?? match.3).map(String.init) }
                    continue
                }
                if ["name", "filename"].contains(where: { key == $0 || key.hasPrefix($0 + "*") }) { declaredName = true }
                guard values[key] == nil else { continue }
                values[key] = match.2.map { String($0).replacing(#/\\(.)/#) { String($0.1) } } ?? match.3.map(String.init)
            }
            return filename ? filenameParameter(name, in: values) : nil
        }
        if let filename = parameter("filename", in: fields["content-disposition"] ?? "") ?? parameter("name"), !filename.isEmpty {
            guard filename != ".", filename != "..", !filename.utf8.contains(UInt8(ascii: "/")), !filename.utf8.contains(0) else {
                return [Part(part: number, type: kind, charset: nil, disposition: disposition, filename: nil, data: nil, text: nil)]
            }
            let file = try attachmentsRoot.flatMap { root in
                try admit(root.appendingPathComponent(number, isDirectory: true).appendingPathComponent(filename, isDirectory: false))
            }
            if let file, let root = attachmentsRoot, let content = try ifPresent({
                try requireInside(file, root: root)
                return try attachment(file, load: loadAttachments)
            }) {
                return [Part(part: number, type: kind, charset: nil, disposition: disposition, filename: filename,
                             data: content.data, text: nil, byteCount: content.bytes)]
            }
            let data = attachmentsRoot != nil && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil : try decode(body, encoding: fields["content-transfer-encoding"])
            return [Part(part: number, type: kind, charset: nil, disposition: disposition, filename: filename, data: data, text: nil)]
        }
        if disposition == "attachment" {
            return [Part(part: number, type: kind, charset: nil, disposition: disposition, filename: nil, data: nil, text: nil)]
        }
        if kind == "message/rfc822" {
            guard !declaredName, disposition == nil || disposition == "inline" else { return [] }
            do {
                let data = try decode(body, encoding: fields["content-transfer-encoding"])
                var children = try mimeParts(data, depth: depth + 1, partNumber: number, forwardRoot: true, attachmentsRoot: attachmentsRoot,
                                             loadAttachments: loadAttachments, admit: admit)
                let inner = displayHeaders(data)
                let labels = ["From", "To", "Date", "Subject"].compactMap { key in inner[key.lowercased()].map { key + ": " + $0 } }
                let heading = (["Forwarded message"] + labels).joined(separator: "\n")
                for index in children.indices where children[index].bodyGroup == nil { children[index].bodyGroup = number }
                return [Part(part: number, type: kind, charset: nil, disposition: disposition, filename: nil, data: nil, text: heading, bodyGroup: number)]
                    + children
            } catch let error as NSError where error.domain == "PartMIMERead" {
                try Task.checkCancellation()
                return [Part(part: number, type: kind, charset: nil, disposition: disposition, filename: nil, data: nil,
                             text: "Forwarded message unreadable (incomplete or unsupported MIME).", bodyGroup: number, unreadableForward: true)]
            }
        }
        if kind.hasPrefix("multipart/") {
            guard let boundary = parameter("boundary"), !boundary.isEmpty else { throw failure() }
            var result: [Part] = [], lines: [String] = [], started = false, closed = false, count = 0
            for line in body.components(separatedBy: "\n") {
                try Task.checkCancellation()
                let marker = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if marker == "--" + boundary || marker == "--" + boundary + "--" {
                    if started {
                        var source = lines.joined(separator: "\n")
                        if source.hasSuffix("\r") { source.removeLast() }
                        guard let data = source.data(using: .isoLatin1) else { throw failure() }
                        count += 1
                        result += try mimeParts(data, depth: depth + 1, partNumber: partNumber.isEmpty ? "\(count)" : "\(partNumber).\(count)",
                            attachmentsRoot: attachmentsRoot, loadAttachments: loadAttachments, admit: admit)
                    }
                    lines = []; started = true
                    if marker == "--" + boundary + "--" { closed = true; break }
                } else if started { lines.append(line) }
            }
            guard closed else { throw failure() }
            return result
        }
        guard ["text/plain", "text/html"].contains(kind) else { return [] }
        let data = try decode(body, encoding: fields["content-transfer-encoding"])
        let charset = parameter("charset") ?? "us-ascii"
        guard let text = string(data, charset: charset) else { throw failure() }
        return [Part(part: number, type: kind, charset: charset, disposition: disposition, filename: nil, data: data, text: text)]
    }

    private static func filenameParameter(_ name: String, in values: [String: String]) -> String? {
        let extended = name + "*"
        let segments = values.keys.filter { $0.hasPrefix(extended) && $0 != extended }
        if segments.isEmpty, values[extended] == nil { return values[name].map { displayWords($0, filename: true) } }
        var bytes = Data(), charset = "us-ascii"
        for index in 0..<max(1, segments.count) {
            let key = segments.isEmpty ? name : extended + String(index)
            let starred = values[key + "*"] != nil
            guard var value = values[key + "*"] ?? values[key] else { return nil }
            if index == 0 && starred {
                let pieces = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                guard pieces.count == 3 else { return nil }
                charset = pieces[0].isEmpty ? "us-ascii" : String(pieces[0])
                value = String(pieces[2])
            }
            guard let raw = value.data(using: .isoLatin1),
                  let part = starred ? escapedBytes(raw, marker: UInt8(ascii: "%")) : raw else { return nil }
            bytes.append(part)
        }
        guard let name = string(bytes, charset: charset) else { return nil }
        return !segments.isEmpty && !segments.contains(where: { $0.hasSuffix("*") }) ? displayWords(name, filename: true) : name
    }

    private static func string(_ data: Data, charset: String) -> String? {
        let id = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        guard id != kCFStringEncodingInvalidId else { return nil }
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(id))
        return String(data: data, encoding: encoding == .ascii ? .utf8 : encoding)
    }

    private static func displayWords(_ value: String, filename: Bool = false) -> String {
        guard value.contains("=?") else { return value }
        var result = "", end = value.startIndex
        for word in value.matches(of: #/=\?([^?\s]+)\?([bBqQ])\?([!->@-~]+)\?=/#) {
            if !filename {
                let left = value[..<word.range.lowerBound].utf8.last, right = value[word.range.upperBound...].utf8.first
                guard [nil, 9, 32].contains(left), [nil, 9, 32].contains(right) else { continue }
            }
            let payload = String(word.3)
            let data = word.2.lowercased() == "b" ? Data(base64Encoded: payload)
                : escapedBytes(Data(payload.replacingOccurrences(of: "_", with: " ").utf8), marker: UInt8(ascii: "="))
            guard let data, let decoded = string(data, charset: String(word.1)), !decoded.isEmpty,
                  decoded.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
            let gap = value[end..<word.range.lowerBound]
            if end == value.startIndex || !gap.allSatisfy(\.isWhitespace) { result += gap }
            result += decoded
            end = word.range.upperBound
        }
        return result + value[end...]
    }

    private static func escapedBytes(_ input: Data, marker: UInt8, allowLiteral: Bool = false) -> Data? {
        func hex(_ byte: UInt8) -> Int? { Character(UnicodeScalar(byte)).hexDigitValue }
        var bytes = Data(), i = 0
        while i < input.count {
            if input[i] == marker {
                if i + 2 < input.count, let high = hex(input[i + 1]), let low = hex(input[i + 2]) {
                    bytes.append(UInt8(high << 4 | low))
                    i += 3
                    continue
                }
                if !allowLiteral { return nil }
            }
            bytes.append(input[i])
            i += 1
        }
        return bytes
    }

    private static func decode(_ body: String, encoding: String?) throws -> Data {
        let data: Data?
        switch encoding?.lowercased() ?? "7bit" {
        case "base64":
            var value = body.filter { !$0.isWhitespace }
            let remainder = value.utf8.count % 4
            if remainder != 0 {
                guard remainder >= 2 else { throw failure() }
                value += String(repeating: "=", count: 4 - remainder)
                let tail = String(value.suffix(4))
                guard !value.dropLast(4).contains("="), let final = Data(base64Encoded: tail), final.base64EncodedString() == tail else { throw failure() }
            }
            data = Data(base64Encoded: value)
        case "quoted-printable":
            guard let encoded = body.replacingOccurrences(of: "=\r\n", with: "")
                .replacingOccurrences(of: "=\n", with: "")
                .data(using: .isoLatin1) else { throw failure() }
            data = escapedBytes(encoded, marker: UInt8(ascii: "="), allowLiteral: true)
        case "7bit", "8bit", "binary": data = body.data(using: .isoLatin1)
        default: throw failure()
        }
        guard let data else { throw failure() }
        return data
    }
}
