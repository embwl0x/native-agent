import Foundation
import NativeAgentShared
import UniformTypeIdentifiers
// Blueprint: | `MakePage.swift` | An HTML page made whole: the pictures, styles, fonts and scripts it names beside it are taken into the page itself, each under the reader's own access check, and what could not be taken is named |

public actor MakePage {
    public struct Whole: Sendable {
        public let file: URL
        public let staged: Bool
        public let left: [String]
    }
    public typealias Refuses = @Sendable (URL) async -> String?

    private static let fileLimit = 10_000_000
    private static let pageLimit = 32_000_000
    private static let deepest = 6
    private static let pieces = try! NSRegularExpression(pattern: #"""
        <!--[\s\S]*?-->|(<style\b[^>]*+>)([\s\S]*?)</style\s*>|(<script\b(?:"[^"]*+"|'[^']*+'|[^'">]++)*+>)[\s\S]*?</script\s*>|(<[a-zA-Z](?:"[^"]*+"|'[^']*+'|[^'">]++)*+>)
        """#, options: [.caseInsensitive])
    private static let attributes = try! NSRegularExpression(pattern: #"\s([a-zA-Z][a-zA-Z:-]*)\s*=\s*("[^"]*+"|'[^']*+'|[^\s"'>]++)"#)
    private static let addresses = try! NSRegularExpression(pattern: #"""
        /\*[\s\S]*?\*/|url\(\s*("[^"]*+"|'[^']*+'|[^)\s"']*+)\s*\)|@import\s+("[^"]*+"|'[^']*+')
        """#, options: [.caseInsensitive])

    private var folder: URL?
    private let refuses: Refuses
    private var left: [String] = []
    private var taken = 0

    private init(folder: URL?, refuses: @escaping Refuses) {
        self.folder = folder
        self.refuses = refuses
    }

    public static func whole(_ file: URL, inItsFolder: Bool = true, refuses: @escaping Refuses) async throws -> Whole {
        let asIs = Whole(file: file, staged: false, left: [])
        guard ["html", "htm", "xhtml"].contains(MakeStudio.fileType(file)),
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= pageLimit,
              let html = String(data: try Data(contentsOf: file), encoding: .utf8) else { return asIs }
        let page = MakePage(folder: inItsFolder ? file.deletingLastPathComponent() : nil, refuses: refuses)
        let (made, left) = try await page.taking(html)
        guard made != html else { return Whole(file: file, staged: false, left: left) }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("make-page-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        let staged = staging.appendingPathComponent(file.lastPathComponent)
        do { try Data(made.utf8).write(to: staged, options: .atomic) }
        catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        return Whole(file: staged, staged: true, left: left)
    }

    private func taking(_ html: String) async throws -> (String, [String]) {
        let source = html as NSString
        var made = "", at = 0
        for match in Self.pieces.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            try Task.checkCancellation()
            made += source.substring(with: NSRange(location: at, length: match.range.location - at))
            at = match.range.location + match.range.length
            let whole = source.substring(with: match.range)
            if match.range(at: 1).location != NSNotFound {
                let style = source.substring(with: match.range(at: 2))
                made += source.substring(with: match.range(at: 1)) + (await styles(style, in: folder, depth: 0)) + "</style>"
            } else if match.range(at: 3).location != NSNotFound {
                let opening = source.substring(with: match.range(at: 3))
                made += await tag(opening) + whole.dropFirst(opening.count)
            } else if match.range(at: 4).location != NSNotFound { made += await tag(whole) } else { made += whole }
        }
        return (made + source.substring(from: at), left)
    }

    private func tag(_ tag: String) async -> String {
        let name = tag.dropFirst().prefix { $0.isLetter || $0.isNumber || $0 == ":" }.lowercased()
        let source = tag as NSString
        let found = Self.attributes.matches(in: tag, range: NSRange(location: 0, length: source.length)).map { match in
            (key: source.substring(with: match.range(at: 1)).lowercased(), range: match.range(at: 2),
             value: Self.unquoted(source.substring(with: match.range(at: 2))).replacingOccurrences(of: "&amp;", with: "&"))
        }
        func value(_ key: String) -> String? { found.first { $0.key == key }?.value }
        if name == "base", let href = value("href") {
            guard Self.scheme(of: href) == nil else {
                folder = nil
                return tag
            }
            folder = folder?.appendingPathComponent(href, isDirectory: true).standardizedFileURL
            return ""
        }
        let relation = value("rel")?.lowercased() ?? ""
        if name == "link", relation.split(separator: " ").contains("stylesheet"), let href = value("href") {
            guard let sheet = await words(href, in: folder) else { return tag }
            let media = value("media").map { " media=\"" + $0.replacingOccurrences(of: "\"", with: "") + "\"" } ?? ""
            return "<style\(media)>" + (await styles(sheet.words, in: sheet.folder, depth: 1)).replacingOccurrences(of: "</style", with: "<\\/style") + "</style>"
        }
        let addressed: Set<String> = switch name {
        case "img", "source": ["src", "srcset"]
        case "video": ["src", "poster"]
        case "audio", "input", "script", "track", "embed": ["src"]
        case "image", "use", "feimage": ["href", "xlink:href"]
        case "object": ["data"]
        case "body", "table", "td", "th": ["background"]
        case "link" where relation.contains("icon"): ["href"]
        default: []
        }
        if name == "script", value("type")?.lowercased() == "module", let src = value("src") {
            leave(src, "a script made of modules stays outside the page")
            return tag
        }
        if ["iframe", "frame"].contains(name), let src = value("src"), Self.isResource(src) { leave(src, "a page inside the page stays outside it") }
        var made = "", at = 0
        for attribute in found {
            let new: String
            if attribute.key == "style" { new = await styles(attribute.value, in: folder, depth: 0) }
            else if attribute.key == "srcset", addressed.contains("srcset") { new = await choices(attribute.value) }
            else if addressed.contains(attribute.key) { new = await address(attribute.value, in: folder, depth: 0) ?? attribute.value }
            else { continue }
            guard new != attribute.value else { continue }
            made += source.substring(with: NSRange(location: at, length: attribute.range.location - at))
            made += "\"" + new.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;") + "\""
            at = attribute.range.location + attribute.range.length
        }
        return made + source.substring(from: at)
    }

    private func choices(_ list: String) async -> String {
        guard !list.contains("data:") else { return list }
        var made: [String] = []
        for choice in list.split(separator: ",") {
            let parts = choice.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let first = parts.first else { continue }
            let taken = await address(String(first), in: folder, depth: 0) ?? String(first)
            made.append(([taken] + parts.dropFirst().map(String.init)).joined(separator: " "))
        }
        return made.joined(separator: ", ")
    }

    private func styles(_ css: String, in folder: URL?, depth: Int) async -> String {
        let source = css as NSString
        var made = "", at = 0
        for match in Self.addresses.matches(in: css, range: NSRange(location: 0, length: source.length)) {
            let imports = match.range(at: 2).location != NSNotFound
            let range = match.range(at: imports ? 2 : 1)
            guard range.location != NSNotFound,
                  let held = await address(Self.unquoted(source.substring(with: range)), in: folder, depth: depth) else { continue }
            made += source.substring(with: NSRange(location: at, length: match.range.location - at))
            made += imports ? "@import \"\(held)\"" : "url(\"\(held)\")"
            at = match.range.location + match.range.length
        }
        return made + source.substring(from: at)
    }

    private func address(_ written: String, in folder: URL?, depth: Int) async -> String? {
        guard let (file, fragment) = await place(written, in: folder), let bytes = await read(file, written: written) else { return nil }
        let type = file.pathExtension.lowercased()
        var held = bytes
        if type == "css" {
            guard depth < Self.deepest else {
                leave(written, "its styles go round in a circle")
                return nil
            }
            held = Data((await styles(String(decoding: bytes, as: UTF8.self), in: file.deletingLastPathComponent(), depth: depth + 1)).utf8)
        }
        guard take(held, named: written) else { return nil }
        let measured = MakeStudio.fileType(file)
        let kind = UTType(filenameExtension: MakeStudio.imageTypes.contains(measured) ? measured : type)?.preferredMIMEType ?? "application/octet-stream"
        return "data:\(kind);base64," + held.base64EncodedString() + fragment
    }

    private func words(_ written: String, in folder: URL?) async -> (words: String, folder: URL)? {
        guard let (file, _) = await place(written, in: folder), let bytes = await read(file, written: written) else { return nil }
        guard take(bytes, named: written) else { return nil }
        return (String(decoding: bytes, as: UTF8.self), file.deletingLastPathComponent())
    }

    private func take(_ bytes: Data, named written: String) -> Bool {
        guard bytes.count <= Self.pageLimit - taken else {
            leave(written, "the page would be too large with it")
            return false
        }
        taken += bytes.count
        return true
    }

    private func place(_ written: String, in folder: URL?) async -> (file: URL, fragment: String)? {
        let address = written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isResource(address) else { return nil }
        if let scheme = Self.scheme(of: address), scheme != "file" {
            leave(address, "it is on the web")
            return nil
        }
        let parts = address.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let path = parts[0].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let spelled = (String(path).hasPrefix("file://") ? String(path.dropFirst(7)) : String(path)).removingPercentEncoding ?? String(path)
        let fragment = parts.count > 1 ? "#" + parts[1] : ""
        let absolute = spelled.hasPrefix("/") ? URL(fileURLWithPath: spelled) : nil
        guard let beside = folder?.appendingPathComponent(spelled).standardizedFileURL ?? absolute else {
            leave(address, "I don't know which folder it is in; pass the page as a file")
            return nil
        }
        if let absolute, !FileManager.default.fileExists(atPath: beside.path) { return (absolute, fragment) }
        return (beside, fragment)
    }

    private func read(_ file: URL, written: String) async -> Data? {
        guard let facts = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), facts.isRegularFile == true, let size = facts.fileSize else {
            leave(written, "it is not there")
            return nil
        }
        if let refusal = await refuses(file) {
            leave(written, refusal)
            return nil
        }
        guard size <= Self.fileLimit else {
            leave(written, "it is over \(Self.fileLimit / 1_000_000) MB")
            return nil
        }
        do { return try Data(contentsOf: file) } catch {
            leave(written, error.localizedDescription)
            return nil
        }
    }

    private func leave(_ written: String, _ why: String) {
        let line = PartFace.oneLine(written, limit: 120) + ": " + why
        if !left.contains(line) { left.append(line) }
    }

    private static func isResource(_ address: String) -> Bool {
        guard !address.isEmpty, !address.hasPrefix("#") else { return false }
        return !["data", "blob", "about", "javascript", "mailto"].contains(scheme(of: address) ?? "")
    }

    private static func scheme(of address: String) -> String? {
        if address.hasPrefix("//") { return "https" }
        guard let colon = address.firstIndex(of: ":") else { return nil }
        let scheme = address[..<colon]
        return !scheme.isEmpty && scheme.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) } ? scheme.lowercased() : nil
    }

    private static func unquoted(_ value: String) -> String {
        guard let first = value.first, value.count > 1, first == "\"" || first == "'", value.last == first else { return value }
        return String(value.dropFirst().dropLast())
    }
}
