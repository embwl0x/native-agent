import DeskCore
import MacNerves
import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ActThings.swift` | What an act was about, read from its own arguments and result: the files it named with their revisions, a file in Make as the version it is, what it named that is not there, the pages it opened, and the session of another agent it read or wrote to and the web page it read, each as of when the act began; a listing or a search only finds, so it names no file it did not open; a command is about the files its words name and the ones that changed where it ran |

enum ActThings {
    private static let limit = 48
    static let finders: Set<String> = ["files.info", "files.list", "files.grep", "files.spotlight"]

    static func named(action: String, arguments: [String: JSONValue], opened: String?, result: JSONValue, sheet: [FileSystemActions.Original]?, readOnly: Bool, started: Date,
                      dataRoot: URL, command: Launch?) -> [DeskThing] {
        let outer = result.objectValue ?? [:], inner = outer["result"]?.objectValue ?? [:]
        let ran = outer["exit_code"] != nil || inner["exit_code"] != nil, finds = readOnly && finders.contains(action)
        let studio = MakeStudio(dataRoot: dataRoot)
        var things: [DeskThing] = []
        func keep(_ thing: DeskThing) {
            if let at = things.firstIndex(where: { $0.name == thing.name && ($0.revision == thing.revision || $0.revision == nil || thing.revision == nil) }) {
                if !things[at].changed, thing.changed || things[at].revision == nil { things[at] = thing }
            } else { things.append(thing) }
        }
        func file(_ url: URL, since: Date?, product: Bool = false) -> DeskThing? {
            guard var file = DeskThing.file(url, changedSince: since) else { return nil }
            if product {
                guard file.changed else { return nil }
                if let command {
                    guard let written = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                          written >= command.began else { return nil }
                }
            } else if let command, let old = command.before[url.path] {
                let changed = !readOnly && (old.absent || old.revision != file.revision)
                file = DeskThing(file.name, revision: file.revision, changed: changed)
            }
            if let made = try? studio.piece(at: url) { return .made(made.ref, version: made.version.n, changed: file.changed) }
            if let left = studio.exported(url) { return .made(left.ref, version: left.version) }
            return file
        }
        func changes(in folder: URL) -> [DeskThing] {
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            return entries.prefix(2_000).compactMap { url -> DeskThing? in
                guard command?.paths.files.contains(url.path) != true else { return nil }
                return file(url, since: command?.began ?? started, product: true)
            }.filter(\.changed)
        }
        func account() -> [DeskThing] {
            Array((things.filter(\.changed) + things.filter { !$0.changed }).prefix(limit))
        }
        if let sheet {
            for original in sheet {
                if let thing = file(URL(fileURLWithPath: original.path), since: nil), original.stands { keep(thing) }
            }
            return account()
        }
        if let command {
            guard ran, arguments[ShellArgs.cmdField.name] != nil else { return [] }
            for path in command.paths.files.sorted() {
                let url = URL(fileURLWithPath: path)
                if let thing = file(url, since: nil) { keep(thing) }
                else if let old = command.before[path], !old.absent || command.paths.redirects.contains(path),
                        let gone = try? DeskThing.missing(path) {
                    keep(DeskThing(path, revision: gone.revision, changed: !readOnly && !old.absent, absent: true))
                }
            }
            if !readOnly {
                for path in command.paths.folders.sorted() {
                    let folder = URL(fileURLWithPath: path, isDirectory: true)
                    if isFolder(folder) { changes(in: folder).forEach(keep) }
                }
            }
            return account()
        }
        if arguments[ShellArgs.cmdField.name] != nil { return [] }
        let base = (arguments["cwd"] ?? outer["cwd"] ?? inner["cwd"])?.nonblankString
            .map { NativeAgentWorkspaceRoot.resolveFileEntryPath($0, dataRoot: dataRoot) }
        func place(_ word: String, given: Bool) {
            guard word.utf8.count <= 1_024, word.contains("/") || word.contains("."), !word.contains("://"), !word.contains("\n") else { return }
            let url = if let base, !word.hasPrefix("/"), !word.hasPrefix("~") { base.appendingPathComponent(word).standardizedFileURL }
                else { NativeAgentWorkspaceRoot.resolveFileEntryPath(word, dataRoot: dataRoot) }
            if let thing = file(url, since: readOnly ? nil : started) {
                if !finds { keep(thing) }
            } else if given, !FileManager.default.fileExists(atPath: url.path) {
                keep(DeskThing(url.path, changed: !readOnly && !ran, absent: true))
            }
        }
        func locates(_ key: String) -> Bool { !readOnly || key.contains("path") || key.contains("file") || key == "destination" }
        if action == "files.read" || action == "read_file",
           arguments["paths"] != nil || inner["pending_pictures"] != nil || outer["pending_pictures"] != nil {
            for row in (inner["files"] ?? outer["files"])?.arrayValue ?? [] {
                guard let member = row.objectValue?["result"], let result = member.objectValue,
                      result["pending_pictures"] == nil, result["result"]?.objectValue?["pending_pictures"] == nil,
                      result["ok"] == .bool(true) || result["status"] != nil || result["image_pixels"] == .bool(true),
                      ChatToolOutcome.hasReadEvidence(member),
                      let path = result["path"]?.stringValue ?? row.objectValue?["name"]?.stringValue else { continue }
                place(path, given: false)
            }
            return account()
        }
        for text in strings(.object(arguments.filter { locates($0.key) })) {
            place(text, given: action.hasPrefix("files.") && ["path", "destination"].contains { arguments[$0]?.stringValue == text })
        }
        let answers = ran ? [] : [outer, inner] + [outer, inner].compactMap { $0["item"]?.objectValue }
        if action == "files.list", arguments["recursive"] != .bool(true), let listing = answers.first(where: { $0["entries"] != nil }),
           listing["has_more"] == .bool(false), listing["truncated"] != .bool(true),
           let count = listing["entries"]?.arrayValue?.count, count == listing["total_visible"]?.exactIntegerValue,
           let path = listing["path"]?.nonblankString, let listed = DeskThing.folder(URL(fileURLWithPath: path)) {
            keep(listed)
        }
        let reported = answers.flatMap { fields in
            fields.flatMap { key, value in readOnly ? (locates(key) ? value.stringValue.map { [$0] } ?? [] : []) : strings(value) }
        }
        for text in reported.prefix(200) { place(text, given: false) }
        if ran, !readOnly, let base, isFolder(base) { changes(in: base).forEach(keep) }
        if AppActionBinding.declaredBinding(action)?.page == "agents" {
            for fields in [arguments] + answers + answers.compactMap({ $0["picked"]?.objectValue }) {
                for id in ["session", "thread"].compactMap({ SessionStory.identifier(fields[$0]) }) { keep(.session(id, read: started)) }
            }
        } else if action == "web.read", let address = arguments["url"]?.nonblankString, address.utf8.count <= 512,
                  ChatSecretRedactor.redactText(address) == address {
            keep(.webPage(address, read: started))
        }
        let revision = answers.lazy.compactMap { $0["version"]?.integerValue }.first
        if let opened {
            if case .page("desk", item: let item?)? = FaceLink(opened), let ref = PageFaceKey.madeRef(item) {
                keep(.made(ref, version: PageFaceKey.madeVersion(item) ?? (try? studio.readMeta(ref))?.versions.last?.n))
            } else { keep(DeskThing(opened, revision: revision)) }
        }
        if action == "reply.attach" {
            let reply = outer["result"]?.objectValue ?? outer
            let items = reply["pictures"]?.arrayValue?.compactMap(\.objectValue) ?? [reply]
            for item in items {
                guard let ref = item["ref"]?.stringValue, let version = item["version"]?.integerValue else { continue }
                keep(.made(ref, version: Int(clamping: version), changed: arguments["path"]?.nonblankString != nil))
            }
        } else if let binding = AppActionBinding.declaredBinding(action) {
            var items = binding.subject.compactMap { ThingArgument.id(arguments[$0] ?? binding.rename[$0].flatMap { arguments[$0] })?.trimmedNonEmpty }
            items += answers.flatMap { fields in ["id", "ref"].compactMap { fields[$0]?.nonblankString } }
            for item in items {
                if let name = AppActionBinding.link(page: binding.page, item: item) {
                    keep(DeskThing(name, revision: revision, changed: !readOnly))
                }
            }
            if readOnly {
                let rows = answers.flatMap { $0.values.flatMap { $0.arrayValue ?? [] } }
                for item in rows.prefix(limit).compactMap({ ($0.objectValue?["id"] ?? $0.objectValue?["ref"])?.nonblankString }) {
                    if let name = AppActionBinding.link(page: binding.page, item: item) { keep(DeskThing(name)) }
                }
            }
        }
        return account()
    }

    static func strings(_ value: JSONValue) -> [String] {
        switch value {
        case .string(let text): [text]
        case .array(let rows): rows.prefix(64).flatMap(strings)
        case .object(let fields): fields.values.flatMap(strings)
        case .null, .bool, .int, .double: []
        }
    }

    private static func isFolder(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path, home = FileManager.default.homeDirectoryForCurrentUser.path
        return path != "/" && home != path && !home.hasPrefix(path + "/")
            && (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }
}
