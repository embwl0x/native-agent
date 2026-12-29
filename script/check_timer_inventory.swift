#!/usr/bin/env swift
import Foundation

// Blueprint: | `check_timer_inventory.swift` | Classify production timer sites and report every ownership or count mismatch |
struct TimerInventoryError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

var errors: [String] = []
struct Rule {
    let path: String
    let needle: String
    let expectedCount: Int
    let classification: String
    let owner: String
}

let validClasses: Set<String> = [
    "external_protocol_poll",
    "timeout_retry_deadline",
    "user_schedule",
    "visible_ui",
    "integrity_sweep",
    "event_deadline",
]
let primitiveNeedles = [
    "Task.sleep(",
    "Thread.sleep(",
    "usleep(",
    ".asyncAfter(",
    "Timer.publish(",
    "Timer.scheduledTimer(",
    "Timer(timeInterval:",
    "DispatchSource.makeTimerSource(",
]

func normalized(_ line: String) -> String {
    line.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "\t", with: " ")
}

func productionFiles(repo: URL) throws -> [URL] {
    struct Scope: Decodable { let sourceRoots: [String] }
    let blueprint = try String(contentsOf: repo.appendingPathComponent("docs/ARCHITECTURE_BLUEPRINT.md"), encoding: .utf8)
    let sections = blueprint.components(separatedBy: "```json architecture-policy\n")
    guard sections.count == 2, let json = sections[1].components(separatedBy: "\n```").first,
          sections[1].contains("\n```") else {
        throw TimerInventoryError("blueprint must contain exactly one closed architecture-policy JSON block")
    }
    let roots = try JSONDecoder().decode(Scope.self, from: Data(json.utf8)).sourceRoots
    guard !roots.isEmpty else { throw TimerInventoryError("production source roots are empty") }
    let fm = FileManager.default
    return roots.flatMap { relative -> [URL] in
        let root = repo.appendingPathComponent(relative, isDirectory: true)
        var faults: [String] = []
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles],
            errorHandler: { url, error in faults.append("\(url.path): \(error)"); return true }
        ) else {
            errors.append("cannot enumerate production root: \(relative)")
            return []
        }
        let files = enumerator.compactMap { item -> URL? in
            guard let url = item as? URL, url.pathExtension == "swift" else { return nil }
            return url
        }
        errors += faults
        return files
    }.sorted { $0.path < $1.path }
}

func occurrences(repo: URL) throws -> [(path: String, line: Int, source: String)] {
    let canonicalRepo = repo.resolvingSymlinksInPath().standardizedFileURL
    let repoPrefix = canonicalRepo.path.hasSuffix("/")
        ? canonicalRepo.path
        : canonicalRepo.path + "/"
    return try productionFiles(repo: repo).flatMap { file -> [(String, Int, String)] in
        let body: String
        do { body = try String(contentsOf: file, encoding: .utf8) }
        catch { errors.append("\(file.path): \(error)"); return [] }
        let canonicalFile = file.resolvingSymlinksInPath().standardizedFileURL.path
        guard canonicalFile.hasPrefix(repoPrefix) else {
            errors.append("production source escapes repository: \(file.path)")
            return []
        }
        guard primitiveNeedles.contains(where: body.contains) else { return [] }
        let relative = String(canonicalFile.dropFirst(repoPrefix.count))
        return body.split(separator: "\n", omittingEmptySubsequences: false)
            .enumerated()
            .compactMap { offset, raw in
                let line = normalized(String(raw))
                guard !line.hasPrefix("//"),
                      primitiveNeedles.contains(where: line.contains) else { return nil }
                return (relative, offset + 1, line)
            }
    }
}

func loadRules(_ path: URL) throws -> [Rule] {
    let raw = try String(contentsOf: path, encoding: .utf8)
    return raw.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { offset, row in
        if row.isEmpty || row.hasPrefix("#") { return nil }
        let fields = row.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 5,
              let count = Int(fields[2]), count > 0,
              validClasses.contains(fields[3]),
              !fields[0].isEmpty, !fields[1].isEmpty, !fields[4].isEmpty else {
            errors.append("\(path.path):\(offset + 1): invalid timer inventory row: \(row)")
            return nil
        }
        return Rule(
            path: fields[0], needle: fields[1], expectedCount: count,
            classification: fields[3], owner: fields[4]
        )
    }
}

func reportFailures() {
    for error in errors { fputs("[timers] \(error)\n", stderr) }
    if !errors.isEmpty { exit(1) }
}

do {
    var repo = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    var printCandidates = false
    var iterator = CommandLine.arguments.dropFirst().makeIterator()
    while let argument = iterator.next() {
        switch argument {
        case "--repo":
            guard let value = iterator.next() else {
                throw TimerInventoryError("--repo requires a path")
            }
            repo = URL(fileURLWithPath: value).standardizedFileURL
        case "--print-candidates": printCandidates = true
        default: throw TimerInventoryError("unknown argument: \(argument)")
        }
    }

    let found = try occurrences(repo: repo)
    if printCandidates {
        for item in found {
            print("\(item.path):\(item.line)\t\(item.source)")
        }
        reportFailures()
        exit(0)
    }

    let rules = try loadRules(repo.appendingPathComponent("script/timer_inventory.tsv"))
    var counts = Array(repeating: 0, count: rules.count)
    for item in found {
        let matches = rules.indices.filter {
            rules[$0].path == item.path
                && (rules[$0].needle == "*" || item.source.contains(rules[$0].needle))
        }
        guard matches.count == 1 else {
            let location = "\(item.path):\(item.line): \(item.source)"
            let fault = matches.isEmpty ? "unclassified production timer" : "timer matches multiple inventory rows"
            errors.append("\(location): \(fault)")
            continue
        }
        counts[matches[0]] += 1
    }
    for (index, rule) in rules.enumerated() where counts[index] != rule.expectedCount {
        errors.append(
            "timer inventory count changed for \(rule.path) [\(rule.needle)]: "
                + "expected \(rule.expectedCount), found \(counts[index])"
        )
    }
    reportFailures()
    let classes = Set(rules.map(\.classification)).sorted().joined(separator: ", ")
    print("[timers] classified \(found.count) production timer/sleep sites across \(rules.count) ownership rules (\(classes))")
} catch {
    errors.append("\(error)")
    reportFailures()
}
