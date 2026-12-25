#!/usr/bin/env swift
import Foundation
import Darwin

var arguments = Array(CommandLine.arguments.dropFirst())
var check = false
var fill = false
var words: [String] = []
var given = FileManager.default.currentDirectoryPath
while !arguments.isEmpty {
    switch arguments.removeFirst() {
    case "--check": check = true
    case "--fill": fill = true
    case "--repo":
        guard !arguments.isEmpty else { fatalError("--repo requires a path") }
        given = arguments.removeFirst()
    case "--help", "-h":
        print("""
            Usage: swift script/generate_architecture_blueprint.swift [WORD ...] [--check | --fill] [--repo PATH]
            Print the source map, or only the rows whose path or responsibility holds every WORD.
            --check  verify that every source file has its row and a table, and the architecture policy
            --fill   write the rows into the document's tables, as the public export does
            """)
        exit(0)
    case let argument:
        guard !argument.hasPrefix("-") else { fatalError("unknown argument: \(argument)") }
        words.append(argument.lowercased())
    }
}
// realpath, not resolvingSymlinksInPath: Foundation maps /private/tmp back to /tmp, while the enumerator hands back /private/tmp paths.
let repo = URL(fileURLWithPath: realpath(given, nil).map { defer { free($0) }; return String(cString: $0) } ?? given)
let document = repo.appendingPathComponent("docs/ARCHITECTURE_BLUEPRINT.md")
let original = try String(contentsOf: document, encoding: .utf8)
struct Policy: Decodable {
    let blueprintRoots: [String]
    let forbiddenFiles: [String]
    let rules: [Rule]
}
struct Rule: Decodable {
    let id: String
    let files: [String]?
    let optionalFiles: [String]?
    let roots: [String]?
    let required: [String]?
    let forbidden: [String]?
    let forbiddenPatterns: [String]?
    let caseInsensitive: Bool?
    let requiredAnyImports: [String]?
    let forbiddenImports: [String]?
    let allowlist: [String: String]?
    let message: String?
}
let policy = original.components(separatedBy: "```json architecture-policy\n")
guard policy.count == 2, policy[1].contains("\n```") else {
    fatalError("blueprint must contain exactly one closed architecture-policy JSON block")
}
let scope = try JSONDecoder().decode(Policy.self, from: Data(policy[1].components(separatedBy: "\n```")[0].utf8))
var sources = ["docs/ARCHITECTURE_BLUEPRINT.md": original]
let roots = Set(scope.blueprintRoots + (check ? scope.rules.flatMap { $0.roots ?? [] } : []))
for root in roots.sorted() {
    let url = repo.appendingPathComponent(root)
    var enumerationError: Error?
    guard FileManager.default.fileExists(atPath: url.path) else {
        fatalError("cannot enumerate source root: \(url.path)")
    }
    if roots.contains(where: { root.hasPrefix($0 + "/") }) { continue }
    guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
        errorHandler: { _, error in enumerationError = error; return false }) else {
        fatalError("cannot enumerate source root: \(url.path)")
    }
    for case let file as URL in files {
        if [".build", "Tests", "tests"].contains(file.lastPathComponent) { files.skipDescendants(); continue }
        let path = String(file.path.dropFirst(repo.path.count + 1))
        guard file.pathExtension == "swift" || (scope.blueprintRoots.contains { path.hasPrefix($0 + "/") }
            && ["js", "sh", "rb", "py", "yml", "yaml"].contains(file.pathExtension)) else { continue }
        sources[path] = try String(contentsOf: file, encoding: .utf8)
    }
    if let enumerationError { throw enumerationError }
}
let sourcePaths = Set(sources.keys)
var rows: [String: String] = [:]
var missing: [String] = []
// Parts must stay byte-identical to their authored digests; read each row from its own header declaration.
func partRow(_ file: URL, _ text: String) -> String? {
    guard let open = text.range(of: "/*"), let close = text.range(of: "*/", range: open.upperBound..<text.endIndex),
          let brace = text[open.upperBound..<close.lowerBound].firstIndex(of: "{"),
          let json = try? JSONSerialization.jsonObject(with: Data(text[brace..<close.lowerBound].utf8)) as? [String: Any] else { return nil }
    let id = json["id"] as? String ?? file.deletingPathExtension().lastPathComponent
    let declared = (json["record"] as? [String: Any])?["description"] as? String
        ?? text[close.upperBound...].split(separator: "\n", omittingEmptySubsequences: false).drop { !$0.hasPrefix("// ") }
            .prefix { $0.hasPrefix("// ") }.map { $0.dropFirst(3) }.joined(separator: " ")
    var words = declared.trimmingCharacters(in: .whitespaces)
    guard !words.isEmpty else { return nil }
    // Skip a name-only sentence so the row explains the part's purpose.
    if let stop = words.range(of: ". ") {
        let rest = words[stop.upperBound...]
        let next = rest.range(of: ". ").map { rest[..<$0.lowerBound] + "." } ?? rest
        words = stop.lowerBound.utf16Offset(in: words) < 24 ? String(next) : String(words[..<stop.lowerBound]) + "."
    }
    return "| `\(file.lastPathComponent)` | \(json["kind"] as? String ?? "part") `\(id)`: \(words.replacingOccurrences(of: "|", with: "/")) |"
}
for path in sources.keys.sorted() {
    guard let root = scope.blueprintRoots.first(where: { path.hasPrefix($0 + "/") }) else { continue }
    let file = repo.appendingPathComponent(path)
    let text = sources[path]!
    let prefix = ["sh", "rb", "py", "yml", "yaml"].contains(file.pathExtension) ? "# Blueprint: " : "// Blueprint: "
    if file.pathExtension == "js", root == "Resources/abilities" {
        guard !text.contains("// Blueprint: ") else { fatalError("parts carry no Blueprint line: \(path)") }
        if let row = partRow(file, text) { rows[path] = row } else { missing.append(path) }
        continue
    }
    let lines = text.components(separatedBy: "\n")
    let headers = lines.filter { $0.hasPrefix(prefix) }
    guard headers.count <= 1 else { fatalError("multiple Blueprint lines: \(file.path)") }
    if let header = headers.first {
        let row = String(header.dropFirst(prefix.count))
        guard row.hasPrefix("| `\(file.lastPathComponent)` | ") || row.hasPrefix("| `\(path)` | "), row.hasSuffix(" |") else {
            fatalError("Blueprint row must name its own file: \(path)")
        }
        rows[path] = row
    } else if file.pathExtension == "swift" && (path.hasPrefix("Modules/") || path.hasPrefix("Sources/")) {
        missing.append(path)
    }
}
if !missing.isEmpty {
    fputs("[blueprint] missing source-owned Blueprint headers:\n" + missing.sorted().joined(separator: "\n") + "\n", stderr)
    exit(1)
}
let begin = "<!-- BEGIN GENERATED BLUEPRINT: "
let end = "<!-- END GENERATED BLUEPRINT -->"
var output: [String] = []
var emptied: [String] = []
var selected: Set<String> = []
var inside = false
var body: [String] = []
var generatedRows: [String] = []
let paths = rows.keys.sorted()
let byDirectory = Dictionary(grouping: paths) { ($0 as NSString).deletingLastPathComponent + "/" }
for line in original.components(separatedBy: "\n") {
    if line.hasPrefix(begin), line.hasSuffix(" -->") {
        guard !inside else { fatalError("nested Blueprint region") }
        inside = true
        output.append(line)
        emptied.append(line)
        body = []
        generatedRows = []
        let selectors = line.dropFirst(begin.count).dropLast(4).split(separator: " ").map(String.init)
        let included = selectors.filter { !$0.hasPrefix("!") }
        let excluded = selectors.filter { $0.hasPrefix("!") }.map { String($0.dropFirst()) }
        let candidates = included.count == 1 && included[0].hasSuffix("/") ? byDirectory[included[0]] ?? [] : paths
        for path in candidates {
            let row = rows[path]!
            let directory = (path as NSString).deletingLastPathComponent + "/"
            guard included.contains(where: {
                ($0 == directory && !row.hasPrefix("| `\(path)` | ")) || fnmatch($0, path, FNM_PATHNAME) == 0
            }), !excluded.contains(where: { fnmatch($0, path, FNM_PATHNAME) == 0 }) else { continue }
            guard selected.insert(path).inserted else { fatalError("Blueprint file selected twice: \(path)") }
            generatedRows.append(row)
        }
    } else if line == end {
        guard inside else { fatalError("unmatched Blueprint end marker") }
        inside = false
        var inserted = false
        for row in body {
            if row.range(of: #"^\| `[^`]+\.[^`/]+` \|"#, options: .regularExpression) != nil {
                if !inserted { output += generatedRows; inserted = true }
            } else {
                output.append(row)
                emptied.append(row)
            }
        }
        if !inserted { output += generatedRows }
        output.append(line)
        emptied.append(line)
    } else if inside {
        body.append(line)
    } else {
        output.append(line)
        emptied.append(line)
    }
}
guard !inside, selected == Set(rows.keys) else { fatalError("unclosed region or unplaced Blueprint lines: \(Set(rows.keys).subtracting(selected).sorted())") }
let generated = output.joined(separator: "\n")
if check {
    guard original == emptied.joined(separator: "\n") || original == generated else {
        fputs("[blueprint] the document's tables must be empty, or filled whole with --fill\n", stderr)
        exit(1)
    }
    var errors: [String] = []
    for path in scope.forbiddenFiles where FileManager.default.fileExists(atPath: repo.appendingPathComponent(path).path) {
        errors.append("forbidden architecture file exists: \(path)")
    }
    for rule in scope.rules { try checkPolicy(rule, errors: &errors) }
    if !errors.isEmpty {
        fputs("[blueprint] ERROR: architecture blueprint or active-instruction drift detected\n", stderr)
        for error in errors.sorted() { fputs("  - \(error)\n", stderr) }
        exit(1)
    }
    print("[blueprint] complete source-owned tables and \(scope.rules.count) policy rules checked; behavioral prose is not type-checked")
    print("[blueprint] checked \(selected.count) source-owned rows")
} else if fill {
    if generated != original { try generated.write(to: document, atomically: true, encoding: .utf8) }
    print("[blueprint] filled \(selected.count) source-owned rows")
} else {
    var folder = ""
    for path in paths {
        let row = rows[path]!
        guard words.allSatisfy({ path.lowercased().contains($0) || row.lowercased().contains($0) }) else { continue }
        let directory = (path as NSString).deletingLastPathComponent
        if directory != folder { print("\n" + directory + "/"); folder = directory }
        print(row)
    }
}

func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
    regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
}

func imports(_ module: String) throws -> NSRegularExpression {
    try NSRegularExpression(
        pattern: #"^\h*(?:@\w+\h+)*(?:(?:public|internal|private|package)\h+)?import\h+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\h+)?"#
            + NSRegularExpression.escapedPattern(for: module) + #"\b"#,
        options: [.anchorsMatchLines]
    )
}

func checkPolicy(_ rule: Rule, errors: inout [String]) throws {
    let fm = FileManager.default
    var paths = Set(rule.files ?? [])
    paths.formUnion((rule.optionalFiles ?? []).filter { fm.fileExists(atPath: repo.appendingPathComponent($0).path) })
    for root in rule.roots ?? [] {
        paths.formUnion(sourcePaths.filter { $0.hasPrefix(root + "/") && $0.hasSuffix(".swift") })
    }
    for (path, owner) in rule.allowlist ?? [:] {
        if !paths.contains(path) { errors.append("[\(rule.id)] obsolete allowlist path: \(path)") }
        if owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("[\(rule.id)] allowlist path has no owning area: \(path)")
        }
    }
    let patterns = try (rule.forbiddenPatterns ?? []).map { pattern in
        (pattern, try NSRegularExpression(pattern: pattern,
            options: rule.caseInsensitive == true ? [.caseInsensitive, .anchorsMatchLines] : [.anchorsMatchLines]))
    }
    let forbiddenImports = try (rule.forbiddenImports ?? []).map { ($0, try imports($0)) }
    let requiredImports = try rule.requiredAnyImports?.map(imports)
    for path in paths.sorted() {
        let url = repo.appendingPathComponent(path)
        guard fm.fileExists(atPath: url.path) else {
            errors.append("[\(rule.id)] required file missing: \(path)")
            continue
        }
        if sources[path] == nil { sources[path] = try String(contentsOf: url, encoding: .utf8) }
        let source = sources[path]!
        let context = "[\(rule.id)] \(path)"
        for marker in rule.required ?? [] where !source.contains(marker) {
            errors.append("\(context): missing required marker: \(marker)")
        }
        for marker in rule.forbidden ?? [] where source.contains(marker) {
            errors.append("\(context): forbidden marker: \(marker)")
        }
        for (pattern, regex) in patterns {
            for (offset, line) in source.components(separatedBy: "\n").enumerated() where matches(regex, in: line) {
                errors.append("\(context):\(offset + 1): forbidden pattern \(pattern). \(rule.message ?? "")")
            }
        }
        for (module, regex) in forbiddenImports where matches(regex, in: source) {
            errors.append("\(context): forbidden import: \(module)")
        }
        if let modules = rule.requiredAnyImports, let requiredImports {
            let hasImport = requiredImports.contains { matches($0, in: source) }
            if hasImport, rule.allowlist?[path] != nil {
                errors.append("\(context): remove satisfied temporary allowlist entry")
            } else if !hasImport, rule.allowlist?[path] == nil {
                errors.append("\(context): must import one of \(modules.joined(separator: ", ")). \(rule.message ?? "")")
            }
        }
    }
}
