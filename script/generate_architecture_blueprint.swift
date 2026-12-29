#!/usr/bin/env swift
import Foundation
import Darwin
// Blueprint: | `generate_architecture_blueprint.swift` | Check the architecture policy and place each source row in the public map |

let mapPath = "docs/ARCHITECTURE_BLUEPRINT.md"
func stop(_ message: String) -> Never {
    fputs("[blueprint] \(mapPath): \(message)\n", stderr)
    exit(1)
}
func required<T>(_ read: () throws -> T) -> T {
    do { return try read() } catch { stop(String(describing: error)) }
}

var arguments = Array(CommandLine.arguments.dropFirst())
var check = false
var fill = false
var given = FileManager.default.currentDirectoryPath
while !arguments.isEmpty {
    switch arguments.removeFirst() {
    case "--check": check = true
    case "--fill": fill = true
    case "--repo":
        guard !arguments.isEmpty else { stop("--repo requires a path") }
        given = arguments.removeFirst()
    case "--help", "-h":
        print("""
            Usage: swift script/generate_architecture_blueprint.swift --check | --fill [--repo PATH]
            script/show finds an owner; this keeps the source map true.
            --check  verify that every source file has its row and a table, and the architecture policy
            --fill   write the rows into the document's tables, as the public export does
            """)
        exit(0)
    case let argument: stop("unknown argument: \(argument). script/show finds an owner.")
    }
}
guard check != fill else { stop("say --check or --fill") }
let repo = URL(fileURLWithPath: realpath(given, nil).map { defer { free($0) }; return String(cString: $0) } ?? given)
let document = repo.appendingPathComponent(mapPath)
let original = required { try String(contentsOf: document, encoding: .utf8) }
struct Policy: Decodable {
    let sourceRoots: [String]
    let sourceExtensions: [String]
    let blueprintFiles: [String]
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
    stop("blueprint must contain exactly one closed architecture-policy JSON block")
}
let scope = required {
    try JSONDecoder().decode(Policy.self, from: Data(policy[1].components(separatedBy: "\n```")[0].utf8))
}
var errors: [String] = []
var sources = [mapPath: original]
func readSource(_ path: String) {
    do { sources[path] = try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8) }
    catch { errors.append("\(path): \(error)") }
}
for path in scope.blueprintFiles { readSource(path) }
let mapped = scope.sourceRoots + scope.blueprintRoots
let roots = Set(mapped + (check ? scope.rules.flatMap { $0.roots ?? [] } : []))
for root in roots.sorted() {
    let url = repo.appendingPathComponent(root)
    var enumerationErrors: [String] = []
    guard FileManager.default.fileExists(atPath: url.path) else {
        errors.append("cannot enumerate source root: \(url.path)")
        continue
    }
    if roots.contains(where: { root.hasPrefix($0 + "/") }) { continue }
    guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
        errorHandler: { url, error in enumerationErrors.append("\(url.path): \(error)"); return true }) else {
        errors.append("cannot enumerate source root: \(url.path)")
        continue
    }
    for case let file as URL in files {
        if [".build", "Tests", "tests"].contains(file.lastPathComponent) { files.skipDescendants(); continue }
        let path = String(file.path.dropFirst(repo.path.count + 1))
        guard file.pathExtension == "swift" || (mapped.contains { path.hasPrefix($0 + "/") }
            && scope.sourceExtensions.contains(file.pathExtension)) else { continue }
        readSource(path)
    }
    errors += enumerationErrors
}
let sourcePaths = Set(sources.keys)
var rows: [String: String] = [:]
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
    if let stop = words.range(of: ". ") {
        let rest = words[stop.upperBound...]
        let next = rest.range(of: ". ").map { rest[..<$0.lowerBound] + "." } ?? rest
        words = stop.lowerBound.utf16Offset(in: words) < 24 ? String(next) : String(words[..<stop.lowerBound]) + "."
    }
    return "| `\(file.lastPathComponent)` | \(json["kind"] as? String ?? "part") `\(id)`: \(words.replacingOccurrences(of: "|", with: "/")) |"
}
for path in sources.keys.sorted() {
    guard scope.blueprintFiles.contains(path) || mapped.contains(where: { path.hasPrefix($0 + "/") }) else { continue }
    let file = repo.appendingPathComponent(path)
    let text = sources[path]!
    let prefix = ["", "sh", "rb", "py", "yml", "yaml"].contains(file.pathExtension) ? "# Blueprint: " : "// Blueprint: "
    if file.pathExtension == "js", path.hasPrefix("Resources/abilities/") {
        if text.contains("// Blueprint: ") { errors.append("\(path): parts carry no Blueprint line") }
        if let row = partRow(file, text) { rows[path] = row }
        else { errors.append("\(path): missing part header or description") }
        continue
    }
    let lines = text.components(separatedBy: "\n")
    let headers = lines.filter { $0.hasPrefix(prefix) }
    if headers.count > 1 { errors.append("\(path): multiple Blueprint lines") }
    if let header = headers.first {
        let row = String(header.dropFirst(prefix.count))
        guard row.hasPrefix("| `\(file.lastPathComponent)` | ") || row.hasPrefix("| `\(path)` | "), row.hasSuffix(" |") else {
            errors.append("\(path): Blueprint row must name its own file")
            continue
        }
        rows[path] = row
    } else {
        errors.append("\(path): missing Blueprint row")
    }
}
let begin = "<!-- BEGIN GENERATED BLUEPRINT: "
let end = "<!-- END GENERATED BLUEPRINT -->"
var output: [String] = []
var emptied: [String] = []
var selected: Set<String> = []
var inside = false
var body: [String] = []
var generatedRows: [String] = []
var tableDrift: [(Int, [String], [String])] = []
let paths = rows.keys.sorted()
let byDirectory = Dictionary(grouping: paths) { ($0 as NSString).deletingLastPathComponent + "/" }
for (offset, line) in original.components(separatedBy: "\n").enumerated() {
    if line.hasPrefix(begin), line.hasSuffix(" -->") {
        if inside { errors.append("\(mapPath):\(offset + 1): nested Blueprint region") }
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
            if !selected.insert(path).inserted { errors.append("\(path): selected twice at \(mapPath):\(offset + 1)") }
            generatedRows.append(row)
        }
    } else if line == end {
        guard inside else { errors.append("\(mapPath):\(offset + 1): unmatched Blueprint end marker"); continue }
        inside = false
        var existing: [String] = []
        for row in body {
            if row.range(of: #"^\| `[^`]+(?:\.[^`/]+|/pre-commit)` \|"#, options: .regularExpression) != nil {
                if existing.isEmpty { output += generatedRows }
                existing.append(row)
            } else {
                output.append(row)
                emptied.append(row)
            }
        }
        if existing.isEmpty { output += generatedRows }
        if existing != generatedRows { tableDrift.append((offset + 1, existing, generatedRows)) }
        output.append(line)
        emptied.append(line)
    } else if inside {
        body.append(line)
    } else {
        output.append(line)
        emptied.append(line)
    }
}
if inside { errors.append("\(mapPath): unclosed Blueprint region") }
for path in Set(rows.keys).subtracting(selected) { errors.append("\(path): missing table") }
let generated = output.joined(separator: "\n")
if check {
    if original != emptied.joined(separator: "\n") && original != generated {
        errors.append("\(mapPath): tables must be empty or filled whole with --fill")
        for (number, actual, expected) in tableDrift {
            errors.append("\(mapPath):\(number): stale or incomplete table")
            for row in Set(actual).symmetricDifference(expected) {
                errors.append("\(mapPath):\(number): row differs: \(row)")
            }
        }
    }
    for path in scope.forbiddenFiles where FileManager.default.fileExists(atPath: repo.appendingPathComponent(path).path) {
        errors.append("\(path): forbidden architecture file exists")
    }
    for rule in scope.rules {
        do { try checkPolicy(rule, errors: &errors) }
        catch { errors.append("\(mapPath) [\(rule.id)]: \(error)") }
    }
}
if !errors.isEmpty {
    for error in errors.sorted() { fputs("[blueprint] \(error)\n", stderr) }
    exit(1)
}
if check {
    print("[blueprint] complete source-owned tables and \(scope.rules.count) policy rules checked; behavioral prose is not type-checked")
    print("[blueprint] checked \(selected.count) source-owned rows")
} else {
    if generated != original { required { try generated.write(to: document, atomically: true, encoding: .utf8) } }
    print("[blueprint] filled \(selected.count) source-owned rows")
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
        if sources[path] == nil {
            do { sources[path] = try String(contentsOf: url, encoding: .utf8) }
            catch { errors.append("\(path): \(error)"); continue }
        }
        guard let source = sources[path] else { continue }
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
