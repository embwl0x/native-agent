import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `AppLife.swift` | `AppLife`: each run of the app, from its own start and goodbye lines in `logs/lives.log`, and how it ended: a goodbye, the report macOS wrote (`SystemReport`), or neither. How the last run ended is a beat of the body, felt once, and a goodbye clears it |

package struct LifeEntry: Codable, Sendable {
    package let startedAt: String
    package let ended: String
    package let endedAt: String?
    package let build: String?
    package let report: String?
}

public struct AppLife: Sendable {
    public enum End: Sendable, Equatable {
        case running, goodbye(Date?), report(SystemReport), unsaid
    }

    public let started: Date
    public let pid: Int32
    public private(set) var build: String?
    public private(set) var end = End.unsaid

    public static let organ = "last_run"
    private static let launchMark = "NativeAgent launched "
    private static let exitMark = "NativeAgent exited"
    private static let log = Mutex<FileHandle?>(nil)

    private static func path(_ dataRoot: URL) -> URL { dataRoot.appendingPathComponent("logs/lives.log") }

    public static func begin(_ dataRoot: URL) throws {
        let lives = path(dataRoot), before = dataRoot.appendingPathComponent("logs/crash-breadcrumbs.log"), files = FileManager.default
        guard log.withLock({ $0 == nil }) else { return }
        try files.createDirectory(at: lives.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !files.fileExists(atPath: lives.path), files.fileExists(atPath: before.path) { try files.moveItem(at: before, to: lives) }
        let opened = open(lives.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard opened >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        log.withLock { $0 = FileHandle(fileDescriptor: opened, closeOnDealloc: true) }
        say(launchMark + Date().ISO8601Format() + " pid \(ProcessInfo.processInfo.processIdentifier) build " + NativeAgentBuildIdentity.current.version)
        atexit { AppLife.say(AppLife.exitMark + " " + Date().ISO8601Format()) }
    }

    private static func say(_ line: String) {
        _ = log.withLock { try? $0?.write(contentsOf: Data(("\n" + line + "\n").utf8)) }
    }

    public static func recent(_ dataRoot: URL, count: Int = 5) throws -> [AppLife] {
        let handle = try FileHandle(forReadingFrom: path(dataRoot))
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: size > 262_144 ? size - 262_144 : 0)
        var lives: [AppLife] = []
        for line in String(decoding: try handle.readToEnd() ?? Data(), as: UTF8.self).split(separator: "\n") {
            if line.hasPrefix(launchMark) {
                let words = line.dropFirst(launchMark.count).split(separator: " ")
                guard words.count >= 3, let started = NativeTimestampFormat.parseISO8601FractionalFirst(String(words[0])), let pid = Int32(words[2]) else { continue }
                lives.append(AppLife(started: started, pid: pid, build: words.count >= 5 ? String(words[4]) : nil))
            } else if line.hasPrefix(exitMark), let last = lives.indices.last, lives[last].end == .unsaid {
                let at = line.dropFirst(exitMark.count).trimmingCharacters(in: .whitespaces)
                lives[last].end = .goodbye(NativeTimestampFormat.parseISO8601FractionalFirst(at))
            }
        }
        if let last = lives.indices.last, lives[last].end == .unsaid, lives[last].pid == ProcessInfo.processInfo.processIdentifier { lives[last].end = .running }
        lives = lives.suffix(count).reversed()
        guard let first = lives.last(where: { $0.end == .unsaid })?.started else { return lives }
        let reports = try SystemReport.all(since: first)
        for index in lives.indices where lives[index].end == .unsaid {
            guard let report = reports.last(where: { $0.pid == lives[index].pid && $0.at >= lives[index].started }) else { continue }
            lives[index].end = .report(report)
            lives[index].build = lives[index].build ?? report.build
        }
        return lives
    }

    package var ended: Date? {
        switch end {
        case .goodbye(let at): at
        case .report(let report): report.at
        case .running, .unsaid: nil
        }
    }

    package var told: LifeEntry {
        let words = switch end {
        case .running: "running now"
        case .goodbye: "quit"
        case .report(let report): report.words
        case .unsaid: "ended with no goodbye and no report from macOS: stopped from outside, force quit or power loss"
        }
        let report: String? = if case .report(let report) = end { report.file.path } else { nil }
        return LifeEntry(startedAt: NativeTimestampFormat.plainZulu(started), ended: words, endedAt: ended.map { NativeTimestampFormat.plainZulu($0) },
            build: build, report: report)
    }

    @concurrent public static func feelLastEnd(_ dataRoot: URL) async {
        let events = FileChangeEvents(paths: [SystemReport.folders[0]], emitInitial: true)
        defer { events.cancel() }
        guard !feel(dataRoot) else { return }
        OrganPulse.record(organ, .held, note: "it ended with no goodbye, and macOS has written no report of it")
        for await _ in events.stream where feel(dataRoot) { return }
    }

    private static func feel(_ dataRoot: URL) -> Bool {
        let last: AppLife?
        do { last = try recent(dataRoot, count: 2).first { $0.end != .running } }
        catch {
            OrganPulse.record(organ, .failed, note: "how it ended could not be read: " + error.localizedDescription)
            return true
        }
        switch last?.end {
        case .report(let report):
            OrganPulse.record(organ, .failed, note: (last?.build.map { "build " + $0 + " " } ?? "it ") + report.words
                + ", at " + report.at.formatted(date: .abbreviated, time: .shortened))
        case .goodbye: OrganPulse.record(organ, .worked, note: "it ended when it was asked to")
        case .unsaid: return false
        case .running, nil: break
        }
        return true
    }
}
