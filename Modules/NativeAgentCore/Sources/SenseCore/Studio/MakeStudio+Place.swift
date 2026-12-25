import Foundation
import NativeAgentShared
// Blueprint: | `MakeStudio+Place.swift` | A reply's chosen version or a verified original or export in its own Make folder, and the exact rendition a mark names |

extension MakeStudio {
    package func place(of file: URL, made: MadeVersion?) throws -> (meta: Meta, version: Version)? {
        let link: MadeVersion
        if let made { link = made }
        else if let left = exported(file) {
            let folder = self.folder(left.ref).appendingPathComponent("out/v\(left.version)", isDirectory: true)
            let parent = file.deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath()
            let root = folder.standardizedFileURL
            guard file.standardizedFileURL.path == file.resolvingSymlinksInPath().path,
                  root.resolvingSymlinksInPath().path == root.path,
                  parent.path == root.path || parent.path == root.appendingPathComponent("unbound").path,
                  KeptCopy.stands(file) else { return nil }
            link = MadeVersion(ref: left.ref, version: left.version)
        } else if let original = try piece(at: file) {
            link = MadeVersion(ref: original.ref, version: original.version.n)
        } else { return nil }
        guard link.ref != Self.tableRef, let meta = try readMeta(link.ref), let version = meta.made(link.version) else { return nil }
        return (meta, version)
    }

    package func markedFile(_ rendition: InHand.Rendition?, of meta: Meta, version: Version) throws -> (file: URL, smaller: Bool)? {
        let original = try checkedFile(meta.ref, version)
        guard FileManager.default.fileExists(atPath: original.path) else { return nil }
        guard let rendition else { return (original, false) }
        if case .reel(let stamp) = rendition {
            guard Self.fileType(original) == Reel.type, try Self.reelRevision(original, takes: Self.takes(of: original)) == stamp else { return nil }
            return (original, false)
        }
        if case .chat = rendition {
            guard Self.fileType(original) != Reel.type, rendition.matches(original) else { return nil }
            return (original, false)
        }
        if case .unknown = rendition { return nil }
        func match(_ file: URL) -> (file: URL, smaller: Bool)? {
            if case .file = rendition, rendition.matches(file) { return (file, false) }
            guard let small = KeptCopy.smaller(of: file, within: MadeFilePart.sizeLimit),
                  small.resolvingSymlinksInPath().path == small.path, rendition.matches(small) else { return nil }
            return (small, true)
        }
        guard Self.fileType(original) == Reel.type else { return match(original) }
        let folder = outFolder(meta.ref, version)
        guard folder.resolvingSymlinksInPath().path == folder.path else { return nil }
        let files = FileManager.default
        var found: (file: URL, smaller: Bool)?
        let films: [URL]
        do { films = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        for film in films where film.lastPathComponent.hasPrefix("film-") {
            let mark = film.lastPathComponent.dropFirst("film-".count)
            guard mark.count == 16, mark.allSatisfy(\.isHexDigit), film.resolvingSymlinksInPath().path == film.path,
                  try film.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
            for file in try files.contentsOfDirectory(at: film, includingPropertiesForKeys: [.isRegularFileKey]) {
                guard file.pathExtension == Reel.leavesAs, try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                      file.resolvingSymlinksInPath().path == file.path, let copy = match(file) else { continue }
                guard found == nil else { return nil }
                found = copy
            }
        }
        return found
    }

    package static func reelRevision(_ file: URL, takes: [String: URL]) throws -> String {
        let stamps = takes.sorted { $0.key < $1.key }.map { address, take in
            let revision = (try? InHand.Rendition.revision(of: take)) ?? "missing"
            return address + " " + take.lastPathComponent + " " + revision
        }
        let source = try InHand.Rendition.revision(of: file)
        return SHA256Hex.of(utf8: ([source] + stamps).joined(separator: "\n"))
    }
}
