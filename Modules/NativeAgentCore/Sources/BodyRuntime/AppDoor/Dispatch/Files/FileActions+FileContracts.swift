import Dispatch
import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import MacNerves
import SenseCore
// Blueprint: | `FileActions+FileContracts.swift` | Declared file read, metadata and mutation forms |

enum FileActions {
    static func present(_ fields: inout [String: JSONValue], action: String) {
        guard action == "files.list" || action == "files.read" || action == "files.excerpt" else { return }
        if fields["has_more"] == .bool(false), fields["truncated"] == .bool(false) { fields["truncated"] = nil }
        if fields["sense_place"] == fields["path"] { fields["sense_place"] = nil }
        if fields["returned_bytes"] == fields["bytes"] { fields["returned_bytes"] = nil }
        if action == "files.read", fields["image_pixels"] == .bool(true) {
            if fields["read_mode"] == .string("sheet"), let files = fields["files"]?.arrayValue {
                fields["files"] = .array(files.map { file in
                    guard var row = file.objectValue, var result = row["result"]?.objectValue, result["image_pixels"] == .bool(true) else { return file }
                    result["image_pixels"] = nil
                    row["result"] = .object(result)
                    return .object(row)
                })
            } else if fields["kind"] == nil, let id = fields["name"]?.stringValue, fields["note"] == .string("Below. " + LocalToolImage.replyHint(id)) {
                fields["note"] = .string("Only you see it. reply.attach {image:\"\(id)\"}. Compare via paths.")
            }
        }
        if fields["name_contains"] == .string("") {
            fields["name_contains"] = nil
            fields["case_sensitive"] = nil
        }
    }
}

struct ReadFileArgs: DoorArgs {
    static let pathField = DoorFieldDescriptor.thing("path", FileEntry.self, "Workspace, project://Name/file, docs/, approved absolute, ~/, or sheet original.")
    static let pathsField = DoorFieldDescriptor.strings("paths", "Pictures side by side in order, named and numbered.", minItems: 1)
    static let sheetField = DoorFieldDescriptor.bool("sheet", "Compare pictures in a folder, optionally filtered by match.")
    static let matchField = DoorFieldDescriptor.string("match", "Folder glob like *.png. Add query to search text.")
    static let queryField = DoorFieldDescriptor.string("query", """
        Lines holding every word. With none, nearest gives the closest by meaning. PDF and Word name the page or paragraph. Check coverage, nearest and next. \
        A record over 24000 bytes needs a direct read.
        """)
    static let tailField = DoorFieldDescriptor.bool("tail", "Last max_lines complete text lines. Follow with position alone.")
    static let startLineField = DoorFieldDescriptor.int("start_line", """
        First line, PDF page or Word paragraph, from 1. Continue with next unchanged.
        """)
    static let maxLinesField = DoorFieldDescriptor.int("max_lines", """
        Lines, pages or paragraphs to read, or matching lines to return (usually 80, up to 240).
        """)
    static let maxBytesField = DoorFieldDescriptor.int("max_bytes", """
        Optional source byte window defaults to 200,000 bytes and is capped there. Large results are delivered through result.page. UTF-8 characters \
        stay whole, and a text window the file continues past ends at its last newline; use at least 4 bytes to ensure progress.
        """)
    static let offsetField = DoorFieldDescriptor.int("offset", """
        Byte offset, default 0. Continue with returned next arguments; positive offsets require version and a UTF-8 boundary.
        """)
    static let versionField = DoorFieldDescriptor.string("version", """
        Omit initially; copy next unchanged. file_changed means restart without version at offset 0 (bytes) or start_line 1 \
        (search); never combine versions.
        """)
    static let positionField = DoorFieldDescriptor.string("position", """
        Copy next unchanged. A plain text position alone follows appended lines, restarting on broken lineage. A document position holds its version.
        """)
    static let afterField = DoorFieldDescriptor.string("after", "Folder search continuation; copy next unchanged.")
    static let atField = DoorFieldDescriptor.number("at", "Second from 0, page or screen from 1, or model angle in degrees.")
    static let intervalField = DoorFieldDescriptor.numbers("interval", "Video, GIF or audio seconds [start,end].", count: 2)
    static let cropField = DoorFieldDescriptor.numbers("crop", "Full-detail [x,y,width,height] in fractions from top left. Add at for sequences.", count: 4)
    static let rawField = DoorFieldDescriptor.bool("raw", "Read the original view instead of its sense.")
    static let wrongField = DoorFieldDescriptor.bool("wrong", "Read the original view and offer sense repair after a successful read.")
    static let whyField = DoorFieldDescriptor.string("why", "Optional explanation of what is wrong with the sense view.")
    static let doorFields = [
        pathField, pathsField, sheetField, matchField, queryField, tailField, startLineField, maxLinesField, maxBytesField, offsetField,
        versionField, positionField, afterField, atField, intervalField, cropField, rawField, wrongField, whyField,
    ]
    let path: String?
    let paths: [String]?
    let sheet: Bool?
    let interval: [Double]?
    let match: String?
    let query: String?
    let tail: Bool?
    let startLine: DoorNumberLiteral?
    let maxLines: DoorNumberLiteral?
    let maxBytes: DoorNumberLiteral?
    let offset: DoorNumberLiteral?
    let version: String?
    let position: String?
    let after: String?
    let at: Double?
    let crop: [Double]?
    let raw: Bool?
    let wrong: Bool?
    let why: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.thing(Self.pathField)?.id
        paths = try door.strings(Self.pathsField)
        interval = try door.numbers(Self.intervalField)
        let asked = try door.bool(Self.sheetField)
        sheet = interval == nil ? asked : nil
        match = try door.string(Self.matchField)
        query = try door.string(Self.queryField)
        tail = try door.bool(Self.tailField)
        startLine = try door.numberLiteral(Self.startLineField)
        maxLines = try door.numberLiteral(Self.maxLinesField)
        maxBytes = try door.numberLiteral(Self.maxBytesField)
        offset = try door.numberLiteral(Self.offsetField)
        version = try door.string(Self.versionField)
        position = try door.string(Self.positionField)
        after = try door.string(Self.afterField)
        at = try door.number(Self.atField)
        crop = try door.numbers(Self.cropField)
        raw = try door.bool(Self.rawField)
        wrong = try door.bool(Self.wrongField)
        why = try door.string(Self.whyField)
        guard (path != nil) != (paths != nil) else {
            throw DoorDecodeError(path: door.path, accepted: "path or ordered picture paths")
        }
        if tail == true, !wire.keys.allSatisfy({ ["path", "tail", "max_lines", "version"].contains($0) }) {
            throw DoorDecodeError(path: door.path, accepted: "tail:true with path and optional max_lines and version")
        }
        if paths != nil || sheet == true {
            guard paths == nil ? match?.isEmpty != true : match == nil && sheet != false && after == nil,
                  wire.keys.allSatisfy({ ["path", "paths", "match", "sheet", "after"].contains($0) }) else {
                throw DoorDecodeError(path: door.path, accepted: "picture paths or folder path with sheet:true and optional match")
            }
        }
        if interval != nil || path?.hasPrefix(FileSystemActions.Original.prefix) == true {
            let extra = Set(wire.keys).subtracting(["path", "at", "crop", "interval"]).sorted()
            guard extra.isEmpty else {
                throw DoorDecodeError(path: door.path, accepted: "path and optional at, crop or interval, without " + extra.joined(separator: " or "))
            }
        }
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = path.map(JSONValue.string)
        fields[Self.pathsField.name] = paths.map { .array($0.map(JSONValue.string)) }
        fields[Self.sheetField.name] = sheet.map(JSONValue.bool)
        fields[Self.intervalField.name] = interval.map { .array($0.map(JSONValue.double)) }
        fields[Self.matchField.name] = match.map(JSONValue.string)
        fields[Self.queryField.name] = query.map(JSONValue.string)
        fields[Self.tailField.name] = tail.map(JSONValue.bool)
        fields[Self.startLineField.name] = startLine?.wire
        fields[Self.maxLinesField.name] = maxLines?.wire
        fields[Self.maxBytesField.name] = maxBytes?.wire
        fields[Self.offsetField.name] = offset?.wire
        fields[Self.versionField.name] = version.map(JSONValue.string)
        fields[Self.positionField.name] = position.map(JSONValue.string)
        fields[Self.afterField.name] = after.map(JSONValue.string)
        fields[Self.atField.name] = at.map(JSONValue.double)
        fields[Self.cropField.name] = crop.map { .array($0.map(JSONValue.double)) }
        fields[Self.rawField.name] = raw.map(JSONValue.bool)
        fields[Self.wrongField.name] = wrong.map(JSONValue.bool)
        fields[Self.whyField.name] = why.map(JSONValue.string)
        return fields
    }
}

protocol FileMetadataArgs: DoorArgs {
    var filePath: String { get }
    var wire: [String: JSONValue] { get }
}

protocol FileMutationArgs: DoorArgs {
    var path: String { get }
    var destinationForAdmission: String? { get }
    var wire: [String: JSONValue] { get }
}

extension FileMutationArgs {
    var destinationForAdmission: String? { nil }
}

struct ListDirArgs: FileMetadataArgs {
    static let pathField = DoorFieldDescriptor.thing("path", FileEntry.self, """
        Folder or project://Name. Empty or omitted means the workspace.
        """)
    static let recursiveField = DoorFieldDescriptor.bool("recursive", FileSystemActions.recursiveListingRule)
    static let picturesField = DoorFieldDescriptor.bool("pictures", "Regular files with recognized picture extensions.")
    static let nameContainsField = DoorFieldDescriptor.string("name_contains", "Literal basename substring.")
    static let sortField = DoorFieldDescriptor.choice("sort", ["name", "newest", "added", "size"], """
        name (default, folders first), newest (file creation), added (to folder), size (allocated bytes, no paging). Latest or largest first, unknown last.
        """)
    static let timeBudgetSecondsField = DoorFieldDescriptor.int("time_budget_seconds", "Size scan only, 1–20 seconds, default 5.")
    static let caseSensitiveField = DoorFieldDescriptor.bool("case_sensitive", "Match case. Default false.")
    static let maxEntriesField = DoorFieldDescriptor.int("max_entries", "Rows per page, 1–200 for chat.")
    static let afterField = DoorFieldDescriptor.string("after", "Copy next for the same list this turn. Omit for a fresh read.")
    static let doorFields = [
        pathField, recursiveField, nameContainsField, sortField, timeBudgetSecondsField, caseSensitiveField, maxEntriesField,
        afterField, picturesField,
    ]
    let path: String?
    let recursive: Bool?
    let pictures: Bool?
    let nameContains: String?
    let sort: String?
    let timeBudgetSeconds: DoorNumberLiteral?
    let caseSensitive: Bool?
    let maxEntries: DoorNumberLiteral?
    let after: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        let folder = try door.value(Self.pathField)
        path = ThingArgument.id(folder.map { ThingArgument.reduced($0, schema: Self.pathField.schema) })
        recursive = try door.bool(Self.recursiveField)
        pictures = try door.bool(Self.picturesField)
        nameContains = try door.string(Self.nameContainsField)
        sort = try door.string(Self.sortField)
        timeBudgetSeconds = try door.numberLiteral(Self.timeBudgetSecondsField)
        caseSensitive = try door.bool(Self.caseSensitiveField)
        maxEntries = try door.numberLiteral(Self.maxEntriesField)
        after = try door.string(Self.afterField)
    }

    var filePath: String { path.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? "." }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = .string(filePath)
        fields[Self.recursiveField.name] = recursive.map(JSONValue.bool)
        fields[Self.picturesField.name] = pictures.map(JSONValue.bool)
        fields[Self.nameContainsField.name] = nameContains.map(JSONValue.string)
        fields[Self.sortField.name] = sort.map(JSONValue.string)
        fields[Self.timeBudgetSecondsField.name] = timeBudgetSeconds?.wire
        fields[Self.caseSensitiveField.name] = caseSensitive.map(JSONValue.bool)
        fields[Self.maxEntriesField.name] = maxEntries?.wire
        fields[Self.afterField.name] = after.map(JSONValue.string)
        return fields
    }
}

struct FileInfoArgs: FileMetadataArgs {
    static let pathField = DoorFieldDescriptor.thing("path", FileEntry.self, "File or folder path, under the same approved roots as files.list.", required: true)
    static let doorFields: [DoorFieldDescriptor] = [pathField]
    let path: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.requiredThing(Self.pathField).id
    }

    var filePath: String { path }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = .string(path)
        return fields
    }
}

struct WriteFileArgs: FileMutationArgs {
    static let pathField = DoorFieldDescriptor.thing("path", FileEntry.self, """
        A relative path such as project/file.txt (resolved inside the canonical NativeAgent workspace), \
        workspace/project/file.txt, or an absolute/~/ path inside another Trust workspace root. Full Mac mode also accepts \
        broader Mac paths, but intentional build/project artifacts belong in the canonical workspace rather than /tmp.
        """, required: true)
    static let contentField = DoorFieldDescriptor.string("content", "Content to write.", required: true)
    static let appendField = DoorFieldDescriptor.bool("append", "Append instead of replacing the file.")
    static let expectedContentSHA256Field = DoorFieldDescriptor.string("expected_content_sha256", """
        Optional SHA-256 of the complete existing file. Before replacement, refuse a missing or changed \
        file with file_changed. Not supported with append.
        """)
    static let doorFields: [DoorFieldDescriptor] = [pathField, contentField, appendField, expectedContentSHA256Field]
    let path: String
    let content: String
    let append: Bool?
    let expectedContentSHA256: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.requiredThing(Self.pathField).id
        content = try door.requiredString(Self.contentField)
        append = try door.bool(Self.appendField)
        expectedContentSHA256 = try door.string(Self.expectedContentSHA256Field)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = .string(path)
        fields[Self.contentField.name] = .string(content)
        fields[Self.appendField.name] = append.map(JSONValue.bool)
        fields[Self.expectedContentSHA256Field.name] = expectedContentSHA256.map(JSONValue.string)
        return fields
    }
}

struct TrashFileArgs: FileMutationArgs {
    static let pathField = DoorFieldDescriptor.thing("path", FileEntry.self, """
        File or folder path; relative paths use NativeAgent's workspace. Full Mac also accepts absolute/~/ paths.
        """, required: true)
    static let doorFields: [DoorFieldDescriptor] = [pathField]
    let path: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.requiredThing(Self.pathField).id
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = .string(path)
        return fields
    }
}

struct MoveFileArgs: FileMutationArgs {
    static let pathField = DoorFieldDescriptor.thing("path", FileEntry.self, """
        Existing file or folder path; relative paths use NativeAgent's workspace. Full Mac also accepts absolute/~/ paths.
        """, required: true)
    static let destinationField = DoorFieldDescriptor.string("destination", """
        Complete new path including the filename or folder name, not just its containing folder. Missing parent folders are created.
        """, required: true)
    static let overwriteField = DoorFieldDescriptor.bool("overwrite", "Replace an existing destination only when explicitly requested. Default false.")
    static let doorFields: [DoorFieldDescriptor] = [pathField, destinationField, overwriteField]
    let path: String
    let destination: String
    let overwrite: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.requiredThing(Self.pathField).id
        destination = try door.requiredString(Self.destinationField)
        overwrite = try door.bool(Self.overwriteField)
    }

    var destinationForAdmission: String? { destination }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = .string(path)
        fields[Self.destinationField.name] = .string(destination)
        fields[Self.overwriteField.name] = overwrite.map(JSONValue.bool)
        return fields
    }
}

struct CopyFileArgs: FileMutationArgs {
    static let pathField = DoorFieldDescriptor.thing("path", FileEntry.self, """
        Existing regular file path; relative paths use NativeAgent's workspace. Full Mac also accepts absolute/~/ paths.
        """, required: true)
    static let destinationField = DoorFieldDescriptor.string("destination", "Complete new file path including the filename. Missing parent folders are created.", required: true)
    static let overwriteField = DoorFieldDescriptor.bool("overwrite", "Replace an existing destination only when explicitly requested. Default false.")
    static let doorFields: [DoorFieldDescriptor] = [pathField, destinationField, overwriteField]
    let path: String
    let destination: String
    let overwrite: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.requiredThing(Self.pathField).id
        destination = try door.requiredString(Self.destinationField)
        overwrite = try door.bool(Self.overwriteField)
    }

    var destinationForAdmission: String? { destination }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = .string(path)
        fields[Self.destinationField.name] = .string(destination)
        fields[Self.overwriteField.name] = overwrite.map(JSONValue.bool)
        return fields
    }
}

extension FileActions {
    private static let canonicalContextExpand = ActionDescriptor(ContextExpandArgs.self,
        name: "context_expand", answers: Either<ContextExpansion, OpenAnswer>.self,
        run: { context, input in
            try await context.client.impl_context_expand(turn: context.turn, invocation: context.invocation, input: input)
        },
        toolClass: .read, capabilities: [.toolCall], whose: .own,
        description: """
            Read an offered atom, a history: message id, a live body: joint (front, browser, files, threads, somatic), a memory: id, \
            a retained result: handle, or a kg: entity id. Atoms, history: and memory: page by characters \
            (offset/max_characters/next_offset); result: pages by section (page/next_page); kg: returns the entity's default neighborhood \
            (no paging; use graph.search for custom limits).
            """
    )

    static let fileActions: [ActionDescriptor] = {
        [
            ActionDescriptor(ReadFileArgs.self, name: "read_file", answers: FileReading.self,
                run: { context, input in
                    try await context.client.dispatchNormalizedFileRead(turn: context.turn, invocation: context.invocation, tool: context.tool, input: input, metadata: context.transportMetadata, surface: context.surface)
                }, toolClass: .read,
                description: """
                    Read a file. Follow next for text (200,000 bytes), next_call for pending pictures. PDF text needs Read PDFs. \
                    Image size and pixels, or OCR without vision. Compare paths or folder path + sheet:true. Video and audio give duration, size, speech, sounds and levels. \
                    Sheets show film and GIF frames, document pages, offline HTML screens or model sides. interval:[start,end] samples seconds, at opens one, crop a part. \
                    Folder match reads pictures and up to 8 other files. Add query to search all matches, up to 50 hits per page, gaps in unread. \
                    Relative to workspace, docs/ to app. Full Mac admits absolute paths except private stores.
                    """
            ),
            canonicalContextExpand,
            ActionDescriptor(ListDirArgs.self, name: "list_dir", answers: FolderListing.self,
                run: { context, args in
                    try await context.client.dispatchNormalizedFileMetadata(turn: context.turn, invocation: context.invocation, tool: context.tool, input: args, surface: context.surface)
                }, toolClass: .read,
                description: """
                    List children or search a tree, hidden names included. See total_matching. \
                    Follow next this turn. See partial_paths for gaps. sort:size measures disk usage. \
                    Relative paths use the workspace, docs/ the app. Full Mac admits absolute paths except private stores.
                    """
            ),
            ActionDescriptor(FileInfoArgs.self, name: "file_info", answers: FileEntry.self,
                run: { context, args in
                    try await context.client.dispatchNormalizedFileMetadata(turn: context.turn, invocation: context.invocation, tool: context.tool, input: args, surface: context.surface)
                }, toolClass: .read,
                description: """
                    Read one approved path's details. Does not follow the final symbolic link. Uses the same file access as files.list.
                    """
            ),
            ActionDescriptor(WriteFileArgs.self, name: "write_file", answers: FileWritten.self,
                run: { context, args in
                    try await context.client.dispatchNormalizedFileMutation(turn: context.turn, invocation: context.invocation, tool: context.tool, input: args, surface: context.surface)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Create or write a file; UTF-8, creating missing parent folders automatically; append is optional. Ordinary project work belongs \
                    in NativeAgent's canonical workspace/ (public installs: ~/Library/Application Support/NativeAgent/workspace). Without Full Mac, \
                    stay within that workspace or a user-added Trust workspace root. Active Full Mac file access permits broader Mac writes except \
                    NativeAgent trust/secrets/provider paths and protected system mutations.
                    """
            ),
            ActionDescriptor(TrashFileArgs.self, name: "trash_file", answers: FileTrashed.self,
                run: { context, args in
                    try await withTaskExecutorPreference(DispatchQueue.global(qos: .utility)) {
                        try await context.client.dispatchNormalizedFileMutation(turn: context.turn, invocation: context.invocation,
                            tool: context.tool, input: args, surface: context.surface)
                    }
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Trash a file or folder for deletion or cleanup. Put back with undo by receipt. Same file access as writing. \
                    If a recoverable move fails, tell the user why and leave the item in place.
                    """
            ),
            ActionDescriptor(MoveFileArgs.self, name: "move_file", answers: FileMoved.self,
                run: { context, args in
                    try await context.client.dispatchNormalizedFileMutation(turn: context.turn, invocation: context.invocation, tool: context.tool, input: args, surface: context.surface)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Move or rename a file or folder; same filesystem, creating missing destination parent folders. Uses the same writable \
                    roots and guards as files.write. Refuses an existing destination unless overwrite:true was explicitly requested; no screen or \
                    Finder interaction needed.
                    """
            ),
            ActionDescriptor(CopyFileArgs.self, name: "copy_file", answers: FileMoved.self,
                run: { context, args in
                    try await context.client.dispatchNormalizedFileMutation(turn: context.turn, invocation: context.invocation, tool: context.tool, input: args, surface: context.surface)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Copy a file; a regular one, preserving its data and metadata and creating missing destination parent folders. Uses the same writable \
                    roots and guards as files.write. Refuses an existing destination unless overwrite:true was explicitly requested; folder copies \
                    are not supported. No screen or Finder interaction needed.
                    """
            ),
        ]
    }()
}
