import Foundation
import NativeAgentShared
// Blueprint: | `MadeShelf.swift` | The files the phone opened lately, whole and on this phone for the pairing they came from: a newer one is laid beside the one it follows and takes its place in one write of its record, so a file being shown or shared stays; kept out of backups, and what was followed, what nobody can name and the oldest past the room they have go when the app next starts, before anything is shown |

actor MadeShelf {
    struct Held: Codable, Sendable {
        let thing: MadeThing
        let file: String
        let version: Int?
        let revision: String
        var opened: Date
    }

    static let shared = MadeShelf()
    private static let room = 200 * 1024 * 1024
    private static let recordName = ".held.json"

    private let root = URL.applicationSupportDirectory.appending(path: "MadeThings", directoryHint: .isDirectory)
    private var hasTidied = false

    func held(_ thing: MadeThing, pairing: String, opening: Bool = true, source: ConversationFile.Source = .current) -> (file: URL, held: Held)? {
        tidy(pairing: pairing)
        let folder = folder(thing, pairing: pairing)
        guard var held = record(in: folder) else { return nil }
        let file = folder.appending(path: held.file)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        if case .captured(let manifest?) = source, !manifest.verifies(file, invalidating: folder.appending(path: Self.recordName)) {
            return nil
        }
        if case .attachment = thing.subject, held.revision.isEmpty {
            guard let bytes = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
            held = Held(thing: held.thing, file: held.file, version: held.version, revision: SHA256Hex.of(bytes), opened: held.opened)
        }
        if opening {
            held.opened = .now
            try? write(held, in: folder)
        }
        return (file, held)
    }

    func keep(_ arrived: URL, as thing: MadeThing, version: Int? = nil, revision: String = "", quietly: Bool = false, pairing: String) throws -> URL {
        tidy(pairing: pairing)
        let folder = folder(thing, pairing: pairing), laid = UUID().uuidString
        let files = FileManager.default
        try files.createDirectory(at: folder.appending(path: laid), withIntermediateDirectories: true)
        var base = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try base.setResourceValues(values)
        let name = laid + "/" + MadeThing.fileName(thing.name, type: thing.type)
        let file = folder.appending(path: name)
        try files.moveItem(at: arrived, to: file)
        try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        try write(Held(thing: thing, file: name, version: version, revision: revision, opened: quietly ? .distantPast : .now), in: folder)
        return file
    }

    func recent(pairing: String) -> [Held] {
        tidy(pairing: pairing)
        return folders(pairing: pairing).compactMap { record(in: $0) }.filter { $0.opened > .distantPast }
    }

    private func folder(_ thing: MadeThing, pairing: String) -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let subject = (try? encoder.encode(thing.subject)) ?? Data()
        let key = SHA256Hex.of(subject)
        return root.appending(path: pairing, directoryHint: .isDirectory).appending(path: key, directoryHint: .isDirectory)
    }

    private func folders(pairing: String) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: root.appending(path: pairing), includingPropertiesForKeys: nil)) ?? []
    }

    private func record(in folder: URL) -> Held? {
        guard let data = try? Data(contentsOf: folder.appending(path: Self.recordName)) else { return nil }
        return try? JSONDecoder().decode(Held.self, from: data)
    }

    private func write(_ held: Held, in folder: URL) throws {
        try JSONEncoder().encode(held).write(to: folder.appending(path: Self.recordName),
                                             options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func tidy(pairing: String) {
        guard !hasTidied else { return }
        hasTidied = true
        let files = FileManager.default
        for other in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where other.lastPathComponent != pairing {
            try? files.removeItem(at: other)
        }
        var left = Self.room
        for (folder, held) in folders(pairing: pairing).map({ ($0, record(in: $0)) }).sorted(by: {
            ($0.1?.opened ?? .distantPast) > ($1.1?.opened ?? .distantPast)
        }) {
            let size = held.flatMap { try? folder.appending(path: $0.file).resourceValues(forKeys: [.fileSizeKey]).fileSize }
            left -= size ?? 0
            guard let held, size != nil, left >= 0 else {
                try? files.removeItem(at: folder)
                continue
            }
            let kept = [Self.recordName, held.file.split(separator: "/").first.map(String.init) ?? held.file]
            for old in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where !kept.contains(old.lastPathComponent) {
                try? files.removeItem(at: old)
            }
        }
    }
}
