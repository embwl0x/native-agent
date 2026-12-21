import Dispatch
import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import MacNerves
import SenseCore
// Blueprint: | `FileActions+FileContracts.swift` | Declared file read, metadata and mutation forms |

enum FileActions {}

struct ReadFileArgs: DoorArgs {
    static let pathField = DoorFieldDescriptor.string("path", """
        Workspace-relative path such as 'project/file.txt', a repo-relative path only when a verified source checkout exists, \
        or an absolute/~/ path under a Trust workspace root. Persona files must use app persona.doc or persona.read. Absolute \
        paths are literal; use ~/Documents/<name> for the user's Documents folder.
        """, required: true)
    static let matchField = DoorFieldDescriptor.string("match", """
        Glob for a folder path, e.g. '*-r4-*.png'. With query, searches the matching files' text instead of reading them.
        """)
    static let queryField = DoorFieldDescriptor.string("query", """
        Search the whole text source for complete lines containing every whitespace-separated term, case-insensitively. Returns \
        records with line positions and full-source coverage, in source order. Pages fit 24000 serialized bytes; a larger \
        single record is refused, never split. Every search returns a position. Continue only with next; max_bytes and offset are \
        byte-mode arguments.
        """)
    static let startLineField = DoorFieldDescriptor.int("start_line", """
        1-based source line. Without query it reads lines from here instead of a byte window; with query it is the search \
        continuation, omitted initially. Continue either with next unchanged.
        """)
    static let maxLinesField = DoorFieldDescriptor.int("max_lines", """
        Lines per read without query, or matching lines per search page with query; default 80, capped at 240.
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
        A position a previous line read or search returned; next carries it. Alone, reads only the lines completed after it, with \
        query only the matching ones, and returns the next position; a replaced, shrunk or rewritten file reports lineage broken \
        and reads from its beginning.
        """)
    static let afterField = DoorFieldDescriptor.string("after", "Folder search continuation; copy next unchanged.")
    static let rawField = DoorFieldDescriptor.bool("raw", "Read the original view instead of its sense.")
    static let wrongField = DoorFieldDescriptor.bool("wrong", "Read the original view and offer sense repair after a successful read.")
    static let whyField = DoorFieldDescriptor.string("why", "Optional explanation of what is wrong with the sense view.")
    static let doorFields = [
        pathField, matchField, queryField, startLineField, maxLinesField, maxBytesField, offsetField,
        versionField, positionField, afterField, rawField, wrongField, whyField,
    ]
    let path: String
    let match: String?
    let query: String?
    let startLine: DoorNumberLiteral?
    let maxLines: DoorNumberLiteral?
    let maxBytes: DoorNumberLiteral?
    let offset: DoorNumberLiteral?
    let version: String?
    let position: String?
    let after: String?
    let raw: Bool?
    let wrong: Bool?
    let why: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.requiredString(Self.pathField)
        match = try door.string(Self.matchField)
        query = try door.string(Self.queryField)
        startLine = try door.numberLiteral(Self.startLineField)
        maxLines = try door.numberLiteral(Self.maxLinesField)
        maxBytes = try door.numberLiteral(Self.maxBytesField)
        offset = try door.numberLiteral(Self.offsetField)
        version = try door.string(Self.versionField)
        position = try door.string(Self.positionField)
        after = try door.string(Self.afterField)
        raw = try door.bool(Self.rawField)
        wrong = try door.bool(Self.wrongField)
        why = try door.string(Self.whyField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = .string(path)
        fields[Self.matchField.name] = match.map(JSONValue.string)
        fields[Self.queryField.name] = query.map(JSONValue.string)
        fields[Self.startLineField.name] = startLine?.wire
        fields[Self.maxLinesField.name] = maxLines?.wire
        fields[Self.maxBytesField.name] = maxBytes?.wire
        fields[Self.offsetField.name] = offset?.wire
        fields[Self.versionField.name] = version.map(JSONValue.string)
        fields[Self.positionField.name] = position.map(JSONValue.string)
        fields[Self.afterField.name] = after.map(JSONValue.string)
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
    static let pathField = DoorFieldDescriptor.string("path", """
        Directory path; omitted or empty lists the folder relative paths start from, as '.' does. Absolute paths are literal; \
        use ~/Documents/<name> for the user's Documents folder; a file_not_found result is a path miss, not a trust denial.
        """)
    static let nameContainsField = DoorFieldDescriptor.string("name_contains", "Optional literal filename substring, not glob or regex; empty means all names.")
    static let sortField = DoorFieldDescriptor.choice("sort", ["name", "newest", "added", "size"], """
        Ordering: name (default, folders first), newest (added then modified date), added (date added only to this folder, for \
        install/download recency, including app bundles; rows include added_at; unknown dates sort last), or size (observed \
        allocated bytes descending). Size scans return total allocated_bytes, size_complete, per-child sizes and partial_paths; \
        incomplete sizes are lower bounds. Size scans cannot be paged; narrow path for more detail.
        """)
    static let timeBudgetSecondsField = DoorFieldDescriptor.int("time_budget_seconds", """
        Disk usage scan budget for sort:size, default 5, range 1–20 seconds; checked between metadata reads.
        """)
    static let caseSensitiveField = DoorFieldDescriptor.bool("case_sensitive", "Whether filename matching is case-sensitive; default false (case-insensitive).")
    static let maxEntriesField = DoorFieldDescriptor.int("max_entries", "Entries per page, default and maximum 200; minimum 1.")
    static let offsetField = DoorFieldDescriptor.int("offset", "Start at 0. For continuation pass the returned next arguments unchanged.")
    static let snapshotField = DoorFieldDescriptor.string("snapshot", """
        Omit or empty on first page. Required with positive offset; copied from next. directory_changed means restart at offset \
        0 without snapshot.
        """)
    static let doorFields = [
        pathField, nameContainsField, sortField, timeBudgetSecondsField, caseSensitiveField, maxEntriesField,
        offsetField, snapshotField,
    ]
    let path: String?
    let nameContains: String?
    let sort: String?
    let timeBudgetSeconds: DoorNumberLiteral?
    let caseSensitive: Bool?
    let maxEntries: DoorNumberLiteral?
    let offset: DoorNumberLiteral?
    let snapshot: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.string(Self.pathField)
        nameContains = try door.string(Self.nameContainsField)
        sort = try door.string(Self.sortField)
        timeBudgetSeconds = try door.numberLiteral(Self.timeBudgetSecondsField)
        caseSensitive = try door.bool(Self.caseSensitiveField)
        maxEntries = try door.numberLiteral(Self.maxEntriesField)
        offset = try door.numberLiteral(Self.offsetField)
        snapshot = try door.string(Self.snapshotField)
    }

    var filePath: String { path.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? "." }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = .string(filePath)
        fields[Self.nameContainsField.name] = nameContains.map(JSONValue.string)
        fields[Self.sortField.name] = sort.map(JSONValue.string)
        fields[Self.timeBudgetSecondsField.name] = timeBudgetSeconds?.wire
        fields[Self.caseSensitiveField.name] = caseSensitive.map(JSONValue.bool)
        fields[Self.maxEntriesField.name] = maxEntries?.wire
        fields[Self.offsetField.name] = offset?.wire
        fields[Self.snapshotField.name] = snapshot.map(JSONValue.string)
        return fields
    }
}

struct FileInfoArgs: FileMetadataArgs {
    static let pathField = DoorFieldDescriptor.string("path", "File or folder path, under the same approved roots as files.list.", required: true)
    static let doorFields: [DoorFieldDescriptor] = [pathField]
    let path: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.requiredString(Self.pathField)
    }

    var filePath: String { path }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = .string(path)
        return fields
    }
}

struct WriteFileArgs: FileMutationArgs {
    static let pathField = DoorFieldDescriptor.string("path", """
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
        path = try door.requiredString(Self.pathField)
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
    static let pathField = DoorFieldDescriptor.string("path", """
        File or folder path; relative paths use NativeAgent's workspace. Full Mac also accepts absolute/~/ paths.
        """, required: true)
    static let doorFields: [DoorFieldDescriptor] = [pathField]
    let path: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.requiredString(Self.pathField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.pathField.name] = .string(path)
        return fields
    }
}

struct MoveFileArgs: FileMutationArgs {
    static let pathField = DoorFieldDescriptor.string("path", """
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
        path = try door.requiredString(Self.pathField)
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
    static let pathField = DoorFieldDescriptor.string("path", """
        Existing regular file path; relative paths use NativeAgent's workspace. Full Mac also accepts absolute/~/ paths.
        """, required: true)
    static let destinationField = DoorFieldDescriptor.string("destination", "Complete new file path including the filename. Missing parent folders are created.", required: true)
    static let overwriteField = DoorFieldDescriptor.bool("overwrite", "Replace an existing destination only when explicitly requested. Default false.")
    static let doorFields: [DoorFieldDescriptor] = [pathField, destinationField, overwriteField]
    let path: String
    let destination: String
    let overwrite: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        path = try door.requiredString(Self.pathField)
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
        name: "context_expand",
        run: { context, input in
            try await context.client.impl_context_expand(turn: context.turn, invocation: context.invocation, input: input)
        },
        toolClass: .read, capabilities: [.toolCall],
        description: """
            Read an offered atom, a history: message id, a live body: joint (front, browser, files, threads, somatic), a memory: id, \
            a retained result: handle, or a kg: entity id. Atoms, history: and memory: page by characters \
            (offset/max_characters/next_offset); result: pages by section (page/next_page); kg: returns the entity's default neighborhood \
            (no paging; use graph.search for custom limits).
            """
    )

    static let fileActions: [ActionDescriptor] = {
        [
            ActionDescriptor(ReadFileArgs.self, name: "read_file",
                run: { context, input in
                    try await context.client.dispatchNormalizedFileRead(turn: context.turn, invocation: context.invocation, tool: context.tool, input: input, metadata: context.transportMetadata, surface: context.surface)
                }, toolClass: .read,
                description: """
                    Read a regular workspace/user-approved file; pipes/devices/sockets return unsupported_file_type. Text: byte windows \
                    (bytes=source size; offset/returned_bytes=current window; max_bytes=limit); follow next/has_more. PDFs: text and page coverage when Read PDFs is on. \
                    Images: PNG/JPEG/WebP/GIF/HEIC/TIFF/BMP pixels with an image slot, recognized text without one; ≤8 MiB/40 MP, first frame oriented/resized to 2048 px. Folder+match: ≤8 files; with query, \
                    the matching lines of up to 8 matching files inside it, at most 50 lines and 30,000 characters, each with its line numbers, version and position. \
                    Read image paths to view; names/consult refs are not viewing. Relative paths use the canonical workspace; verified development \
                    checkouts also allow repo-relative paths. Full Mac file access admits absolute Mac paths except NativeAgent \
                    trust/secrets/provider paths; Absolute paths are literal; use ~/Documents/... for Documents. The default byte window is 200,000 bytes.
                    """
            ),
            canonicalContextExpand,
            ActionDescriptor(ListDirArgs.self, name: "list_dir",
                run: { context, args in
                    try await context.client.dispatchNormalizedFileMetadata(turn: context.turn, invocation: context.invocation, tool: context.tool, input: args, surface: context.surface)
                }, toolClass: .read,
                description: """
                    List/filter immediate names in an approved folder. sort:size reads allocated disk usage for the folder and its children within \
                    a time budget, naming partial paths and lower bounds. Ordinary listings return bounded pages and next arguments; read selected \
                    text with files.excerpt. Public/app-only relative paths use the canonical workspace; verified development checkouts also accept \
                    repo-relative paths. Full Mac permits absolute paths except NativeAgent trust/secrets/provider paths.
                    """
            ),
            ActionDescriptor(FileInfoArgs.self, name: "file_info",
                run: { context, args in
                    try await context.client.dispatchNormalizedFileMetadata(turn: context.turn, invocation: context.invocation, tool: context.tool, input: args, surface: context.surface)
                }, toolClass: .read,
                description: """
                    Read one approved path's name, directory and regular flags, size in bytes and modified ISO 8601 date. Does not follow the final \
                    symbolic link. Uses the same file access as files.list.
                    """
            ),
            ActionDescriptor(WriteFileArgs.self, name: "write_file",
                run: { context, args in
                    try await context.client.dispatchNormalizedFileMutation(turn: context.turn, invocation: context.invocation, tool: context.tool, input: args, surface: context.surface)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Create or write a UTF-8 file, creating missing parent folders automatically; append is optional. Ordinary project work belongs \
                    in NativeAgent's canonical workspace/ (public installs: ~/Library/Application Support/NativeAgent/workspace). Without Full Mac, \
                    stay within that workspace or a user-added Trust workspace root. Active Full Mac file access permits broader Mac writes except \
                    NativeAgent trust/secrets/provider paths and protected system mutations.
                    """
            ),
            ActionDescriptor(TrashFileArgs.self, name: "trash_file",
                run: { context, args in
                    try await withTaskExecutorPreference(DispatchQueue.global(qos: .utility)) {
                        try await context.client.dispatchNormalizedFileMutation(turn: context.turn, invocation: context.invocation,
                            tool: context.tool, input: args, surface: context.surface)
                    }
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Move a file or folder to the Trash for delete, remove or clean-up requests. Reversible: returns the original path and \
                    trash_path; restore from the Trash if needed. Uses the same workspace or Full Mac file access as writing files. \
                    If a recoverable move fails, tell the user why and leave the item in place.
                    """
            ),
            ActionDescriptor(MoveFileArgs.self, name: "move_file",
                run: { context, args in
                    try await context.client.dispatchNormalizedFileMutation(turn: context.turn, invocation: context.invocation, tool: context.tool, input: args, surface: context.surface)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Move or rename a file or folder on the same filesystem, creating missing destination parent folders. Uses the same writable \
                    roots and guards as files.write. Refuses an existing destination unless overwrite:true was explicitly requested; no screen or \
                    Finder interaction needed.
                    """
            ),
            ActionDescriptor(CopyFileArgs.self, name: "copy_file",
                run: { context, args in
                    try await context.client.dispatchNormalizedFileMutation(turn: context.turn, invocation: context.invocation, tool: context.tool, input: args, surface: context.surface)
                },
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                description: """
                    Copy a regular file, preserving its data and metadata and creating missing destination parent folders. Uses the same writable \
                    roots and guards as files.write. Refuses an existing destination unless overwrite:true was explicitly requested; folder copies \
                    are not supported. No screen or Finder interaction needed.
                    """
            ),
        ]
    }()
}
