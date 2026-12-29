import Foundation
import NativeAgentShared
import PersistenceCore
import SystemConfiguration
// Blueprint: | `CopyPlace.swift` | Where copies stand: this root's own folder in iCloud Drive, recorded in `backups/`, the same shape on this Mac when iCloud Drive is off, and the small file that says whose a folder is |

struct CopyPlace: Equatable, Sendable {
    let folder: URL
    let cloud: Bool

    static func cloudParent() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
            .appendingPathComponent("NativeAgent-Backups", isDirectory: true)
    }

    static func driveIsOn() -> Bool {
        FileManager.default.fileExists(atPath: cloudParent().deletingLastPathComponent().path)
    }

    static func onThisMac(_ root: URL) -> CopyPlace {
        CopyPlace(folder: root.appendingPathComponent("backups", isDirectory: true), cloud: false)
    }

    static func own(_ root: URL) throws -> CopyPlace? {
        try CopyHome.read(root).map { CopyPlace(folder: cloudParent().appendingPathComponent($0.folder, isDirectory: true), cloud: true) }
    }

    static func openOwn(_ root: URL) throws -> CopyPlace {
        let parent = cloudParent()
        try CopyFiles.requireFolder(parent.deletingLastPathComponent())
        let home = try CopyHome.read(root) ?? CopyHome.make(root)
        let place = CopyPlace(folder: parent.appendingPathComponent(home.folder, isDirectory: true), cloud: true)
        try FileManager.default.createDirectory(at: place.folder, withIntermediateDirectories: true)
        try CopyFiles.requireFolder(place.folder)
        return place
    }

    static func folderName(at date: Date) -> String { "auto-" + stamp(milliseconds: true).string(from: date) }

    static func isCopyFolderName(_ name: String) -> Bool { date(ofFolder: name) != nil }

    static func date(ofFolder name: String) -> Date? {
        guard name.hasPrefix("auto-") else { return nil }
        let formatter = stamp(milliseconds: name.count == "auto-yyyy-MM-dd-HHmmss-SSS".count)
        let text = String(name.dropFirst("auto-".count))
        return formatter.date(from: text).flatMap { formatter.string(from: $0) == text ? $0 : nil }
    }

    static func stamp(milliseconds: Bool) -> DateFormatter { milliseconds ? fine : plain }

    private static let fine = formatter("yyyy-MM-dd-HHmmss-SSS"), plain = formatter("yyyy-MM-dd-HHmmss")

    private static func formatter(_ form: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = form
        return formatter
    }

    func entries() throws -> [URL] {
        guard try CopyFiles.exists(folder) else { return [] }
        try CopyFiles.requireFolder(folder)
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }

    static func dated(_ entries: [URL]) throws -> [(url: URL, date: Date)] {
        try entries.compactMap { url in
            guard let date = Self.date(ofFolder: url.lastPathComponent), try CopyFiles.isFolder(url) else { return nil }
            return (url, date)
        }
    }

    static func agentName(in root: URL) -> String? {
        guard let bytes = try? VolumeIO.contents(of: root.appendingPathComponent("memory/profile.json")),
              case .string(let name)? = (try? JSONValue.parse(bytes))?.objectValue?["name"] else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func macName() -> String? {
        let name = (SCDynamicStoreCopyComputerName(nil, nil)) as String?
        return name?.isEmpty == false ? name : nil
    }
}

struct CopyHome: Codable, Sendable {
    let id: String
    let folder: String
    var notMine: [String]?

    static func url(_ root: URL) -> URL { root.appendingPathComponent("backups/copies.json") }

    static func read(_ root: URL) throws -> CopyHome? {
        guard let bytes = try CopyFiles.smallFile(url(root), limit: 1_048_576) else { return nil }
        let home: CopyHome
        do { home = try JSONDecoder().decode(CopyHome.self, from: bytes) } catch {
            throw CopyFiles.error(422, "backups/copies.json, which says which folder in iCloud is mine, cannot be read: \(error.localizedDescription)")
        }
        guard CopyFiles.isValidPath(home.folder), !home.folder.contains("/") else {
            throw CopyFiles.error(422, "backups/copies.json names a folder that cannot be one: \(home.folder.prefix(200))")
        }
        return home
    }

    static func make(_ root: URL) throws -> CopyHome {
        let id = UUID().uuidString.lowercased()
        let name = (CopyPlace.agentName(in: root) ?? "Agent").map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }
        let safe = String(String(name).drop { $0 == "." || $0 == " " }.prefix(60))
        let home = CopyHome(id: id, folder: (safe.isEmpty ? "Agent" : safe) + " " + id.prefix(6))
        try home.save(root)
        return home
    }

    func save(_ root: URL) throws { try CopyFiles.writeEncoded(self, to: Self.url(root)) }
}

struct CopyAbout: Codable, Equatable, Sendable {
    static let filename = "about.json"
    var app = "NativeAgent"
    let id: String
    let agent: String?
    let mac: String?
    let lastCopy: String
    let lastCopyAt: String
    let version: String?

    static func read(_ folder: URL) throws -> CopyAbout? {
        let url = folder.appendingPathComponent(filename)
        guard try CopyFiles.exists(url) else { return nil }
        guard try CloudFiles.isHere(url) else { return nil }
        guard let bytes = try CopyFiles.smallFile(url, limit: 65_536) else { return nil }
        let about = try JSONDecoder().decode(CopyAbout.self, from: bytes)
        return about.app == "NativeAgent" ? about : nil
    }
}
