import CoreFoundation
import CoreGraphics
import Darwin
import DeskCore
import Foundation
import ImageIO
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import UniformTypeIdentifiers
// Blueprint: | `MacChatFiles.swift` | The Mac composer's read-only snapshots, screen originals with pointer fractions, sources and live folder grants by id, pinned for copies by saved messages and checkpoints, released after the last use |

public actor MacChatFiles {
    public static let shared = MacChatFiles()

    static let held = "chat/held"
    static let folders = "chat/folders"
    private var opened = Set<URL>()

    public func reopen(_ root: URL) {
        guard opened.insert(root).inserted else { return }
        collect(root)
    }

    struct DraftFile: Decodable {
        struct Local: Decodable {}
        let id: String
        let name: String
        let byteCount: Int
        let mimeType: String
        let local: Local?
    }

    private struct Draft: Decodable {
        struct Sent: Decodable { let attachments: [DraftFile] }
        let attachments: [DraftFile]
        let sent: [Sent]
    }

    static func drafts(_ root: URL, passingUnreadable: Bool = false) throws -> [DraftFile] {
        let folders: [URL]
        do { folders = try FileManager.default.contentsOfDirectory(at: WindowPicture(dataRoot: root).words, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        var held: [DraftFile] = []
        for folder in folders {
            let url = folder.appendingPathComponent("words.json")
            do {
                let draft = try JSONDecoder().decode(Draft.self, from: Data(contentsOf: url))
                held += draft.attachments
                held += draft.sent.flatMap(\.attachments)
            } catch CocoaError.fileReadNoSuchFile { continue }
            catch is DecodingError where passingUnreadable { nativeLog("The unsent words at %@ could not be read; going back leaves them here.", url.path) }
        }
        return held
    }

    public func collect(_ root: URL, released: [String]? = nil, cleared: String? = nil) {
        do {
            let files = FileManager.default
            let places: [URL]
            if let released {
                places = try released.flatMap { id in try [Self.place(id, root, folder: false), Self.place(id, root, folder: true)] }
            } else {
                places = try [false, true].flatMap { folder -> [URL] in
                    do { return try files.contentsOfDirectory(at: Self.home(root, folder: folder), includingPropertiesForKeys: nil) }
                    catch CocoaError.fileReadNoSuchFile { return [] }
                }
            }
            guard !places.isEmpty else { return }
            let held = Set(try Self.drafts(root).map(\.id))
            let asked = Set(places.map(\.lastPathComponent))
            var saved: [String: Set<String>] = [:]
            var archive: ChatSessionRetention.ArchiveTranscriptCatalog?
            for place in places where !held.contains(place.lastPathComponent) {
                let id = place.lastPathComponent
                if released == nil, cleared == nil, id.hasPrefix("."), UUID(uuidString: String(id.dropFirst())) != nil {
                    do { try files.removeItem(at: place) }
                    catch { nativeLog("Interrupted attachment intake could not be removed: %@", error.localizedDescription) }
                    continue
                }
                guard UUID(uuidString: id)?.uuidString == id else { continue }
                do {
                    let selection = try Self.record(place)
                    if let cleared, !selection.sessions.contains(cleared) { continue }
                    for session in selection.sessions where saved[session] == nil {
                        guard NativeAgentChatSessionID.normalizedPathComponent(session) == session else { throw CocoaError(.fileReadCorruptFile) }
                        if archive == nil { archive = try ChatSessionRetention.archiveTranscriptCatalog(dataRoot: root) }
                        guard archive?.unavailableSessionIDs.contains(session) != true else { throw CocoaError(.fileReadUnknown) }
                        var ids = Set<String>()
                        for file in archive?.files[session] ?? [] { ids.formUnion(try Self.named(asked, in: file)) }
                        let live = DataRootPaths.liveTranscript(session, in: root)
                        if try CopyFiles.exists(live) { ids.formUnion(try Self.named(asked, in: live)) }
                        else if archive?.sessionIDs.contains(session) != true { throw CocoaError(.fileReadNoSuchFile) }
                        for turn in try TurnCheckpoint.turnIds(dataRoot: root, sessionId: session) {
                            let path = try TurnCheckpoint.path(dataRoot: root, sessionId: session, turnId: turn)
                            ids.formUnion(try Self.named(asked, in: path))
                        }
                        saved[session] = ids
                    }
                    if !selection.sessions.contains(where: { saved[$0]?.contains(id) == true }) { try files.removeItem(at: place) }
                } catch CocoaError.fileReadNoSuchFile { continue }
                catch { nativeLog("Chat selection could not be released: %@", error.localizedDescription) }
            }
        } catch CocoaError.fileReadNoSuchFile { return }
        catch { nativeLog("Chat selections could not be checked: %@", error.localizedDescription) }
    }

    static func heldIDs(_ root: URL) throws -> Set<String> {
        do { return Set(try FileManager.default.contentsOfDirectory(atPath: home(root, folder: false).path).filter { UUID(uuidString: $0)?.uuidString == $0 }) }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }

    static func named(_ ids: Set<String>, in file: URL) throws -> Set<String> {
        try CopyFiles.requireFile(file)
        guard !ids.isEmpty else { return [] }
        let bytes = try Data(contentsOf: file, options: .alwaysMapped)
        return unsafe bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Set<String> in
            var found = Set<String>(), dash = 8
            while dash + 28 <= raw.count {
                if unsafe raw[dash] == 45 && raw[dash + 5] == 45 && raw[dash + 10] == 45 && raw[dash + 15] == 45 {
                    let id = unsafe String(decoding: raw[(dash - 8)..<(dash + 28)], as: UTF8.self)
                    if ids.contains(id) { found.insert(id) }
                }
                dash += 1
            }
            return found
        }
    }

    static func pair(_ id: String, in root: URL, matching draft: DraftFile? = nil) throws -> [String] {
        let folder = try place(id, root, folder: false)
        try CopyFiles.requireFolder(root.appendingPathComponent("chat"))
        try CopyFiles.requireFolder(home(root, folder: false))
        try CopyFiles.requireFolder(folder)
        try CopyFiles.requireFolder(folder.appendingPathComponent("file"))
        try CopyFiles.requireFile(folder.appendingPathComponent("selection.json"))
        let selection = try record(folder)
        guard selection.folder == nil, !selection.name.contains("\0") else { throw CocoaError(.fileReadCorruptFile) }
        if let draft {
            guard selection.name == draft.name, selection.bytes == draft.byteCount, selection.mime == draft.mimeType else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        let file = try selection.address(in: folder)
        try CopyFiles.requireFile(file)
        let prefix = held + "/" + id + "/"
        return [prefix + "selection.json", prefix + "file/" + selection.name]
    }

    typealias PinnedFile = (path: String, stamp: String?, mode: Int)

    func pin(_ ids: Set<String>, root: URL, into data: URL) throws -> (files: [PinnedFile], excluded: [WithheldFile]) {
        var files: [PinnedFile] = [], excluded: [WithheldFile] = []
        for id in ids.sorted() where UUID(uuidString: id)?.uuidString == id {
            try Task.checkCancellation()
            do {
                let paths = try Self.pair(id, in: root)
                if let path = paths.first(where: { !CopyLaw.isHeld($0) || !CopyFiles.isValidPath($0) }) {
                    excluded.append(WithheldFile(path: path, reason: CopyLaw.isKey(path) ? CopyLaw.lookedLikeKey : "its name cannot be written in a copy"))
                    continue
                }
                var pinned: [PinnedFile] = []
                for path in paths {
                    let destination = data.appendingNativeRelativePath(path)
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let source = root.appendingNativeRelativePath(path)
                    guard let info = try CopyFiles.entry(source) else { throw CocoaError(.fileReadNoSuchFile) }
                    try FileManager.default.copyItem(at: source, to: destination)
                    guard try CopyFiles.entry(source).map(CopyStamp.of) == CopyStamp.of(info) else { throw CocoaError(.fileReadUnknown) }
                    pinned.append((path, CopyStamp.of(info), Int(info.st_mode & 0o777)))
                }
                files += pinned
            } catch {
                guard !(error is CancellationError), !DiskRoom.full(error) else { throw error }
                try? FileManager.default.removeItem(at: data.appendingNativeRelativePath(Self.held + "/" + id))
                excluded.append(WithheldFile(path: Self.held + "/" + id, reason: "this attachment could not be read: " + String(error.localizedDescription.prefix(200))))
            }
        }
        return (files, excluded)
    }

    private struct Selection: Codable {
        let name: String
        let mime: String
        let bytes: Int
        let source: String?
        let folder: ResourceGrant?
        var pointer: CGPoint?
        var sessions: Set<String> = []

        func address(in place: URL) throws -> URL {
            if let folder {
                let url = try MacChatFiles.resolve(folder)
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard url.isFileURL, try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                return url
            }
            let url = place.appendingPathComponent("file/" + name, isDirectory: false)
            let facts = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard facts?.isRegularFile == true, facts?.fileSize == bytes else {
                throw FaceActRouter.failure("attachment_changed", "I can’t find the original copy of \(name). Attach it again.")
            }
            return url
        }

        func receipt(id: String, at url: URL) -> FaceAttachment {
            var ready = FaceAttachment(id: id, name: name, mimeType: mime, byteCount: bytes, resource: nil, bytes: nil)
            let pictured = mime.hasPrefix("image/") || mime == "application/pdf"
            ready.local = .init(png: pictured ? MacChatFiles.preview(url) : nil, items: folder == nil ? nil : MacChatFiles.count(url))
            return ready
        }

        func write(in place: URL) throws {
            try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(self), to: place.appendingPathComponent("selection.json"))
        }
    }

    private static func home(_ root: URL, folder: Bool) -> URL {
        root.appendingPathComponent(folder ? folders : held, isDirectory: true)
    }

    private static func place(_ id: String, _ root: URL, folder: Bool) throws -> URL {
        guard UUID(uuidString: id)?.uuidString == id else { throw CocoaError(.fileReadInvalidFileName) }
        return home(root, folder: folder).appendingPathComponent(id, isDirectory: true)
    }

    private static func record(_ place: URL) throws -> Selection {
        let data = try Data(contentsOf: place.appendingPathComponent("selection.json"))
        let selection = try JSONDecoder().decode(Selection.self, from: data)
        guard !["", ".", ".."].contains(selection.name), !selection.name.contains("/") else { throw CocoaError(.fileReadInvalidFileName) }
        return selection
    }

    static func sharedFolders(_ root: URL) throws -> (paths: [String: Date], unavailable: Int) {
        var paths = [String: Date](), unavailable = 0
        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(at: home(root, folder: true),
                includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)
        } catch CocoaError.fileReadNoSuchFile { return ([:], 0) }
        for item in items where UUID(uuidString: item.lastPathComponent) != nil {
            do {
                let selection = try record(item)
                guard selection.folder != nil, !selection.sessions.isEmpty else { continue }
                let path = try selection.address(in: item).path
                guard let date = try item.resourceValues(forKeys: [.creationDateKey]).creationDate else { throw CocoaError(.fileReadUnknown) }
                paths[path] = max(paths[path] ?? date, date)
            } catch { unavailable += 1 }
        }
        return (paths, unavailable)
    }

    private static func resolve(_ grant: ResourceGrant) throws -> URL {
        do { return try grant.resolveURL() }
        catch { throw FaceActRouter.failure("attachment_grant_stale", "I can’t reach \(grant.name) on this Mac. Attach it again.") }
    }

    private static func count(_ url: URL) -> Int? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.dirattr = attrgroup_t(ATTR_DIR_ENTRYCOUNT)
        var result: (UInt32, UInt32) = (0, 0)
        guard unsafe getattrlist(url.path, &attributes, &result, 8, 0) == 0, result.0 == 8 else { return nil }
        return Int(result.1)
    }

    private static func preview(_ url: URL) -> Data? {
        let data = NSMutableData()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = TranscriptAttachmentPreview.thumbnail(from: source, maxDimension: 80),
              let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, nil)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }

    public func keep(_ value: FaceAttachment, root: URL) throws -> FaceAttachment {
        reopen(root)
        guard let grant = value.resource, !grant.writable else { throw CocoaError(.fileReadNoPermission) }
        let source = try Self.resolve(grant)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let facts = try source.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
        let folder = facts.isDirectory == true
        let destination = try Self.place(value.id, root, folder: folder)
        if case .present = SnapshotTailOpLog.fileStamp(destination) {
            let known = try Self.record(destination)
            guard known.source == source.path, known.name == value.name, known.bytes == value.byteCount else {
                throw FaceActRouter.failure("attachment_changed", "That attachment has changed. Choose it again.")
            }
            return try known.receipt(id: value.id, at: known.address(in: destination))
        }
        guard source.isFileURL, facts.isSymbolicLink != true, source.lastPathComponent == value.name, !["", ".", ".."].contains(value.name),
              !value.name.contains("/"),
              folder || (facts.isRegularFile == true && facts.fileSize == value.byteCount) else {
            throw FaceActRouter.failure("attachment_changed", "I can’t read that selection as it was. Choose the file or folder again.")
        }
        let mime = folder ? ChatAttachmentTypeResolver.folderMIME : ChatAttachmentTypeResolver.anyTypeAndMime(forExtension: source.pathExtension).mime
        let selection = Selection(name: value.name, mime: mime, bytes: folder ? 0 : value.byteCount, source: source.path,
                                  folder: folder ? grant : nil)
        return try store(selection, id: value.id, at: destination, directory: folder ? source : nil) { copy in
            let before = SnapshotTailOpLog.fileStamp(source)
            let flags = copyfile_flags_t(COPYFILE_CLONE | COPYFILE_EXCL | COPYFILE_NOFOLLOW_SRC | COPYFILE_DATA)
            guard unsafe copyfile(source.path, copy.path, nil, flags) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let saved = try copy.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            guard saved.isSymbolicLink != true, saved.isRegularFile == true, saved.fileSize == value.byteCount,
                  before != nil, before == SnapshotTailOpLog.fileStamp(source) else {
                throw FaceActRouter.failure("attachment_changed", "The file changed while I was keeping it. Choose it again.")
            }
        }
    }

    public func keepScreen(_ png: Data, pointer: CGPoint? = nil, root: URL) throws -> FaceAttachment {
        reopen(root)
        let id = UUID().uuidString
        let selection = Selection(name: "screen.png", mime: "image/png", bytes: png.count, source: nil, folder: nil, pointer: pointer)
        return try store(selection, id: id, at: Self.place(id, root, folder: false), directory: nil) { copy in
            try DurableFiles.writeDataAtomicDurable(png, to: copy)
        }
    }

    private func store(_ selection: Selection, id: String, at destination: URL, directory: URL?, write: (URL) throws -> Void) throws -> FaceAttachment {
        let place = destination.deletingLastPathComponent().appendingPathComponent("." + id, isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: place, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let copy = place.appendingPathComponent("file/" + selection.name, isDirectory: false)
            if directory == nil {
                try files.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: false)
                try write(copy)
                try files.setAttributes([.posixPermissions: 0o400], ofItemAtPath: copy.path)
            }
            let ready = selection.receipt(id: id, at: directory ?? copy)
            try selection.write(in: place)
            try files.moveItem(at: place, to: destination)
            return ready
        } catch {
            try files.removeItem(at: place)
            throw error
        }
    }

    func send(_ received: FaceAttachment, session: String, root: URL) throws -> MultimodalAttachment {
        let value: FaceAttachment
        if received.local == nil { value = try keep(received, root: root) }
        else { value = received }
        let place = try Self.place(value.id, root, folder: value.mimeType == ChatAttachmentTypeResolver.folderMIME)
        var selection = try Self.record(place)
        guard selection.name == value.name, selection.mime == value.mimeType, selection.bytes == value.byteCount,
              NativeAgentChatSessionID.normalizedPathComponent(session) == session else { throw CocoaError(.fileReadCorruptFile) }
        let url = try selection.address(in: place)
        if selection.sessions.insert(session).inserted { try selection.write(in: place) }
        return MultimodalAttachment(id: value.id, type: value.transcriptType, base64: "", mime: value.mimeType,
            name: value.name, byteSize: value.byteCount, path: selection.folder == nil ? url.path : nil)
    }

    static func savedFile(_ attachment: MultimodalAttachment, root: URL) throws -> (url: URL, pointer: CGPoint?) {
        guard let path = attachment.path else { throw CocoaError(.fileReadNoSuchFile) }
        let url = URL(fileURLWithPath: path)
        if let held = try heldFile(attachment, root: root), held.selection.folder == nil { return (url, held.selection.pointer) }
        guard SecurityCenter.isSelfOrAncestor(root: root.appendingPathComponent("chat/attachments"), of: url) else {
            throw CocoaError(.fileReadNoPermission)
        }
        try VerifiedPath.confirmNoSymlink(url)
        return (url, nil)
    }

    static func location(_ attachment: MultimodalAttachment, root: URL) throws -> (path: String, source: String?)? {
        guard let held = try heldFile(attachment, root: root), let source = held.selection.source else { return nil }
        return (held.url.path, held.selection.folder == nil ? source : nil)
    }

    private static func heldFile(_ attachment: MultimodalAttachment, root: URL) throws -> (url: URL, selection: Selection)? {
        guard attachment.base64.isEmpty, attachment.mime == ChatAttachmentTypeResolver.folderMIME ||
                attachment.path?.hasPrefix(home(root, folder: false).path + "/") == true else { return nil }
        let place = try Self.place(attachment.id, root, folder: attachment.mime == ChatAttachmentTypeResolver.folderMIME)
        let selection = try record(place)
        let url = try selection.address(in: place)
        guard attachment.mime == selection.mime, attachment.name == selection.name, attachment.byteSize == selection.bytes,
              selection.folder != nil || attachment.path == url.path else { throw CocoaError(.fileReadCorruptFile) }
        return (url, selection)
    }
}
