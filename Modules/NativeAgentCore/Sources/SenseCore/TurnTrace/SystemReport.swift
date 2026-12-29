import Foundation
import Synchronization
// Blueprint: | `SystemReport.swift` | `SystemReport`: a report macOS wrote because it ended this app, read from the ones it keeps (a crash, a kill for memory, a kill for overuse) as when, why, which part and which build. A report of overuse that ended nothing is none |

public struct SystemReport: Sendable, Equatable {
    public enum Kind: Sendable { case crash, memory, stopped }

    public let file: URL
    public let kind: Kind
    public let at: Date
    public let why: String
    public let part: String?
    public let build: String?
    public let pid: Int32

    public var words: String {
        let how = switch kind {
        case .crash: "crashed"
        case .memory: "was ended by macOS for memory"
        case .stopped: "was stopped by macOS"
        }
        return how + " (" + why + ")" + (part.map { ", in " + $0 } ?? "")
    }

    public static let folders = [URL.libraryDirectory, URL(fileURLWithPath: "/Library", isDirectory: true)]
        .map { $0.appendingPathComponent("Logs/DiagnosticReports", isDirectory: true) }

    private static let read = Mutex<[URL: (written: Date, report: SystemReport?)]>([:])

    static func all(since: Date) -> (reports: [SystemReport], issue: String?) {
        let app = ProcessInfo.processInfo.processName
        var reports: [SystemReport] = []
        var issue: String?
        for folder in folders {
            let files: [URL]
            do { files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) }
            catch CocoaError.fileReadNoSuchFile { continue }
            catch {
                if issue == nil { issue = folder.path + ": " + error.localizedDescription }
                continue
            }
            for file in files {
                let name = file.lastPathComponent
                guard name.hasPrefix(app + "-") || name.hasPrefix(app + "_") || name.hasPrefix("JetsamEvent-") else { continue }
                do {
                    guard let written = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    guard written >= since, let report = try kept(file, written: written, app: app), report.at >= since else { continue }
                    reports.append(report)
                } catch {
                    if issue == nil { issue = name + ": " + error.localizedDescription }
                }
            }
        }
        return (reports.sorted { $0.at > $1.at }, issue)
    }

    private static func kept(_ file: URL, written: Date, app: String) throws -> SystemReport? {
        if let known = read.withLock({ $0[file] }), known.written == written { return known.report }
        let data = try Data(contentsOf: file)
        guard !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let report: SystemReport?
        if file.pathExtension == "diag" { report = try overuse(String(decoding: data.prefix(65_536), as: UTF8.self), file: file) }
        else {
            guard let end = data.firstIndex(of: 10),
                  let body = try JSONSerialization.jsonObject(with: data[data.index(after: end)...]) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if file.lastPathComponent.hasPrefix("JetsamEvent-") { report = try memory(body, app: app, file: file) }
            else { report = try crash(body, app: app, file: file) }
        }
        read.withLock { $0[file] = (written, report) }
        return report
    }

    private static func crash(_ body: [String: Any], app: String, file: URL) throws -> SystemReport? {
        guard let bundle = body["bundleInfo"] as? [String: Any], let id = bundle["CFBundleIdentifier"] as? String else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard id == Bundle.main.bundleIdentifier else { return nil }
        guard let at = date(body["captureTime"] as? String), let pid = body["pid"] as? Int,
              let exception = body["exception"] as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        let termination = body["termination"] as? [String: Any]
        let why = termination?["indicator"] as? String ?? exception["signal"] as? String ?? exception["type"] as? String ?? "no reason recorded"
        let images = (body["usedImages"] as? [[String: Any]] ?? []).map { $0["name"] as? String ?? "" }
        let threads = body["threads"] as? [[String: Any]] ?? []
        let thread = (body["faultingThread"] as? Int).flatMap { threads.indices.contains($0) ? threads[$0] : nil }
        let frames = body["lastExceptionBacktrace"] as? [[String: Any]] ?? thread?["frames"] as? [[String: Any]] ?? []
        return SystemReport(file: file, kind: .crash, at: at, why: why, part: part(frames, images: images, app: app),
                            build: bundle["CFBundleShortVersionString"] as? String, pid: Int32(clamping: pid))
    }

    private static func part(_ frames: [[String: Any]], images: [String], app: String) -> String? {
        let places = frames.compactMap { frame -> (image: String, symbol: String, source: String?)? in
            guard let index = frame["imageIndex"] as? Int, images.indices.contains(index), let symbol = frame["symbol"] as? String else { return nil }
            let name = symbol.hasPrefix("(") ? symbol[...] : symbol.prefix { $0 != "(" }
            return (images[index], String(name.prefix(80)), (frame["sourceFile"] as? String)?.split(separator: "/").last.map(String.init))
        }
        if let own = places.first(where: { $0.image == app && $0.source?.hasSuffix(".swift") == true }) {
            return (own.source ?? app) + ", " + own.symbol
        }
        return places.first { !$0.image.hasPrefix("libsystem_") }.map { $0.symbol + " of " + $0.image }
    }

    private static func memory(_ body: [String: Any], app: String, file: URL) throws -> SystemReport? {
        guard let processes = body["processes"] as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
        guard let ended = processes.first(where: { $0["name"] as? String == app && $0["reason"] != nil }) else { return nil }
        guard let at = date(body["date"] as? String), let pid = ended["pid"] as? Int else { throw CocoaError(.fileReadCorruptFile) }
        return SystemReport(file: file, kind: .memory, at: at, why: ended["reason"] as? String ?? "no reason recorded", part: nil, build: nil,
                            pid: Int32(clamping: pid))
    }

    private static func overuse(_ text: String, file: URL) throws -> SystemReport? {
        let lines = text.split(separator: "\n")
        func field(_ name: String) -> String? {
            lines.first { $0.hasPrefix(name + ":") }.map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) }
        }
        guard let id = field("Identifier"), let action = field("Action taken") else { throw CocoaError(.fileReadCorruptFile) }
        guard id == Bundle.main.bundleIdentifier, action != "none" else { return nil }
        guard let at = date(field("End time") ?? field("Date/Time")), let pid = field("PID").flatMap({ Int32($0) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let place = lines.first { $0.contains(".swift:") }?.firstMatch(of: /[\w+]+\.swift/).map { String($0.output) }
        return SystemReport(file: file, kind: .stopped, at: at, why: (field("Event") ?? "overuse") + ": " + action, part: place,
                            build: field("Version")?.split(separator: " ").first.map(String.init), pid: pid)
    }

    private static func date(_ text: String?) -> Date? {
        guard let text, text.count >= 25 else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return format.date(from: "\(text.prefix(19)) \(text.suffix(5))")
    }
}
