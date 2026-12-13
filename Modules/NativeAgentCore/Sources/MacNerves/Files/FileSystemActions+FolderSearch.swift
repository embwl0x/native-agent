import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `FileSystemActions+FolderSearch.swift` | One text search across a folder's matching files, held inside that folder and to grep's 50-record and 30,000-character ceilings, continuing at the first omitted record |
extension FileSystemActions {
    static func searchFolder(_ folder: URL, pattern: String, input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue {
        switch input["after"] {
        case nil, .null?, .string?: break
        default: return errResult("after must be a string", code: "bad_input")
        }
        let names: [String]
        switch folderFileNames(in: folder, pattern: pattern) {
        case .success(let found): names = found
        case .failure(let failure): return errResult(failure.message, code: failure.code, path: failure.code == "file_not_found" ? folder : nil)
        }
        let after = input["after"]?.stringValue ?? ""
        let resumeText = input["position"]?.stringValue ?? ""
        let resume: String? = after.isEmpty || resumeText.isEmpty ? nil : resumeText
        let ordered = after.isEmpty ? names
            : names.filter { $0.localizedStandardCompare(after) == .orderedDescending || (resume != nil && $0 == after) }
        let requestedMax = max(1, min(safeInt(input["max_lines"], default: 80) ?? 80, 240))
        let recordLimit = connectorGrepMaxResults, characterLimit = connectorResultMaxChars
        var base = input
        for key in ["match", "after", "start_line", "version", "position", "offset"] { base[key] = nil }
        var files: [JSONValue] = [], quiet: [JSONValue] = [], unread: [JSONValue] = []
        var records = 0, used = 0, searched = 0, processed = 0
        var cursor: [String: JSONValue] = resume.map { ["after": .string(after), "position": .string($0)] }
            ?? (after.isEmpty ? [:] : ["after": .string(after)])
        var next: [String: JSONValue]?
        for name in ordered {
            if Task.isCancelled { return errResult("The folder search stopped before it finished.", code: "cancelled") }
            if processed == folderReadLimit || records >= recordLimit || used >= characterLimit { next = cursor; break }
            processed += 1
            let child = resolvePath(folder.appendingPathComponent(name).path, repoRoot: ctx.repoRoot, workspaceRoot: ctx.workspaceRoot)
            guard isWithinRoots(child, [folder]) else {
                unread.append(.object(["name": .string(name), "error_code": .string("outside_folder"),
                    "error": .string("This entry leads outside \(folder.path), so it was not searched.")]))
                cursor = ["after": .string(name)]
                continue
            }
            var single = base
            single["path"] = .string(child.path)
            single["max_lines"] = .int(Int64(min(requestedMax, recordLimit - records)))
            if let resume, processed == 1, name == after { single["position"] = .string(resume) }
            let result = fileExcerpt(single, ctx, pageBytes: min(excerptPageBytes, characterLimit - used))
            let fields = result.objectValue ?? [:]
            if fields["error_code"] == .string("cancelled") { return result }
            guard fields["ok"] == .bool(true) else {
                if fields["error_code"] == .string("excerpt_too_large"), records > 0 { next = cursor; break }
                unread.append(.object(["name": .string(name), "error_code": fields["error_code"] ?? .null, "error": fields["error"] ?? .null]))
                cursor = ["after": .string(name)]
                continue
            }
            searched += 1
            let found = fields["records"]?.arrayValue ?? []
            records += found.count
            used += found.reduce(0) { $0 + excerptRecordSize($1.objectValue?["text"]?.stringValue ?? "") }
            if found.isEmpty {
                quiet.append(.object(["name": .string(name), "version": fields["version"] ?? .null, "position": fields["position"] ?? .null]))
            } else {
                files.append(.object(["name": .string(name), "result": result]))
            }
            if fields["has_more"] == .bool(true), let position = fields["position"] {
                next = ["after": .string(name), "position": position]
                break
            }
            cursor = ["after": .string(name)]
        }
        var result: [String: JSONValue] = [
            "ok": .bool(true),
            "status": .string(next != nil || !unread.isEmpty ? "partial" : "ok"),
            "path": .string(folder.path), "match": .string(pattern), "query": .string(input["query"]?.stringValue ?? ""),
            "matched": .int(Int64(names.count)), "searched": .int(Int64(searched)), "records": .int(Int64(records)),
            "files": .array(files), "no_match": .array(quiet), "unread": .array(unread),
            "has_more": .bool(next != nil),
            "coverage_note": .string("""
                Each file in files carries its matching lines with line numbers, its version and its position; no_match keeps each quiet \
                file's version and position; unread names files that could not be searched and why. One reading searches at most \
                \(folderReadLimit) files and returns at most \(recordLimit) lines and \(characterLimit) characters of them; next \
                continues at the first line or file left out.
                """),
        ]
        if var next {
            result["files_left"] = .int(Int64(ordered.count - processed))
            next["path"] = .string(folder.path)
            next["match"] = .string(pattern)
            for key in ["query", "max_lines"] where (input[key] ?? .null) != .null { next[key] = input[key] }
            result["next"] = .object(next)
        }
        return .object(result)
    }
}
