import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
import os

// Blueprint: | `ChatCancelFlag.swift` | `ChatCancelFlag`: Owns live Stop registration, durable named intent and the Quit verdict |

public enum ChatCancelFlag {
    public struct InFlightTurn: Sendable {
        public let runId: String
        public let sessionId: String
        public let turnId: String
        public let acceptedAt: Date
        public let stop: URL
        fileprivate let modelPresentation: TurnPresentationModelCall.InFlight?
        fileprivate let token: UUID

        package var modelCall: TurnPresentationModelCall? { modelPresentation?.current }
    }

    private enum Intent: Sendable, Equatable { case requested, delivered }

    private struct Entry {
        let turn: InFlightTurn
        var intent: Intent?
        var pendingWrites: Set<UUID> = []
        var settled = false
        var readFailure: String?
    }

    private enum Registration: TurnPart { static let unset: InFlightTurn? = nil }

    private static func sessions(in dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("chat/sessions", isDirectory: true).standardizedFileURL
    }

    private static func sessions(containing marker: URL) -> URL {
        marker.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
    }

    private static func marker(dataRoot: URL, sessionId: String) -> URL {
        sessions(in: dataRoot).appendingPathComponent(sessionId, isDirectory: true).appendingPathComponent("cancelled.flag")
    }

    private static func tagged(_ file: URL, runId: String) -> URL {
        var parts = URLComponents(url: file, resolvingAgainstBaseURL: false)!
        parts.fragment = runId
        return parts.url!
    }

    private static func stopRecord(_ sessions: URL, runId: String) -> URL {
        let digest = SHA256Hex.of(utf8: runId)
        return sessions.appendingPathComponent(".stop/\(digest)")
    }

    private static func sessionKey(_ flag: URL) -> String { flag.deletingLastPathComponent().standardizedFileURL.path }

    package static func accept(_ turn: Turn, sessionId: String) throws -> Turn {
        guard registration(on: turn) == nil, let session = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            throw ToolFailureError("A turn needs one Stop registration for a valid conversation.", effects: .none)
        }
        let stop = tagged(marker(dataRoot: turn.dataRoot, sessionId: session), runId: turn.run)
        let entry = InFlightTurn(runId: turn.run, sessionId: session, turnId: turn.id, acceptedAt: Date(), stop: stop,
            modelPresentation: turn[TurnPresentationModelCall.InFlight.self], token: UUID())
        let accepted = registry.withLock { runs in
            let key = sessionKey(stop)
            let root = sessions(in: turn.dataRoot).path
            guard !runs.inFlight.values.contains(where: { entries in
                entries[turn.run].map { sessions(containing: $0.turn.stop).path == root } == true
            }) else { return false }
            runs.inFlight[key, default: [:]][turn.run] = Entry(turn: entry)
            runs.recent.removeAll { $0 == key }
            runs.latest[key] = turn.run
            return true
        }
        guard accepted else {
            throw ToolFailureError("The data root already holds the run.", effects: .none)
        }
        NotificationCenter.default.post(InFlightDidChange())
        var held = turn
        held[Registration.self] = entry
        return held
    }

    private static func registration(on turn: Turn) -> InFlightTurn? {
        guard let entry = turn[Registration.self], entry.turnId == turn.id, entry.runId == turn.run else { return nil }
        return entry
    }

    package static func stop(on turn: Turn) -> URL? { registration(on: turn)?.stop }

    package static func requireStop(on turn: Turn, sessionId: String) throws -> URL {
        guard let entry = registration(on: turn), entry.sessionId == NativeAgentChatSessionID.normalizedPathComponent(sessionId),
              registry.withLock({ runs in
                  guard let held = runs.inFlight[sessionKey(entry.stop)]?[entry.runId] else { return false }
                  return held.turn.token == entry.token && !held.settled
              }) else {
            throw ToolFailureError("The turn has no Stop registration for this conversation.", effects: .none)
        }
        return entry.stop
    }

    package static func finish(_ turn: Turn) {
        guard let entry = registration(on: turn) else { return }
        let changed = registry.withLock { runs in
            let key = sessionKey(entry.stop)
            guard runs.inFlight[key]?[entry.runId]?.turn.token == entry.token else { return false }
            runs.inFlight[key]?[entry.runId]?.settled = true
            return runs.releaseSettled(key: key, runId: entry.runId)
        }
        if changed { NotificationCenter.default.post(InFlightDidChange()) }
    }

    public struct InFlightDidChange: NotificationCenter.AsyncMessage {
        public typealias Subject = NSObject
        public init() {}
    }

    package struct Interruption: NotificationCenter.AsyncMessage {
        package typealias Subject = NSObject
    }

    package static var isRestarting: Bool { registry.withLock { $0.restarting } }

    public static func interruptForRestart() {
        registry.withLock { $0.restarting = true }
        NotificationCenter.default.post(Interruption())
    }

    package static func interruptedForRestart(_ flag: URL?, producerInterrupted: Bool = false) -> Bool {
        guard let flag, producerInterrupted || isRestarting else { return false }
        return !hasStopIntent(flag)
    }

    package static func hasStopIntent(_ flag: URL?) -> Bool {
        guard let flag else { return false }
        if isRaised(flag) { return true }
        return registry.withLock { runs in
            flag.fragment.flatMap { runs.inFlight[sessionKey(flag)]?[$0]?.intent } != nil
        }
    }

    package static func interruptedForRestart(dataRoot: URL, sessionId: String, runId: String) -> Bool {
        interruptedForRestart(tagged(marker(dataRoot: dataRoot, sessionId: sessionId), runId: runId))
    }

    package static func hasStopIntent(dataRoot: URL, sessionId: String, runId: String) -> Bool {
        hasStopIntent(tagged(marker(dataRoot: dataRoot, sessionId: sessionId), runId: runId))
    }

    public static func inFlightRunIDs() -> Set<String> {
        registry.withLock { Set($0.inFlight.values.flatMap { $0.keys }) }
    }

    public static func inFlightTurns(dataRoot: URL) -> [InFlightTurn] {
        let root = sessions(in: dataRoot).path
        return registry.withLock { runs in
            runs.inFlight.values.flatMap { $0.values.map(\.turn) }.filter { sessions(containing: $0.stop).path == root }
        }
    }

    package struct Request: Sendable {
        fileprivate let marker: URL
        fileprivate let sessionId: String
        package let runIDs: [String]
        fileprivate let writeID: UUID
        package let hasLiveTarget: Bool
    }

    package static func request(dataRoot: URL, sessionId: String, runIDs: [String] = []) throws -> Request {
        guard let session = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            throw ToolFailureError("Cannot cancel chat session: invalid chat session id", effects: .none)
        }
        let path = marker(dataRoot: dataRoot, sessionId: session)
        return registry.withLock { runs in
            let key = sessionKey(path)
            let going = Array(runs.inFlight[key, default: [:]].keys) + runs.commands[key, default: [:]].values
            let targets = !runIDs.isEmpty ? runIDs : going.isEmpty ? runs.latest[key].map { [$0] } ?? [] : going
            let ids = Array(Set(targets)).sorted()
            let writeID = UUID()
            var live = runs.commands[key, default: [:]].values.contains(where: ids.contains)
            for id in ids where runs.inFlight[key]?[id] != nil {
                live = true
                if runs.inFlight[key]?[id]?.intent == nil { runs.inFlight[key]?[id]?.intent = .requested }
                runs.inFlight[key]?[id]?.pendingWrites.insert(writeID)
            }
            return Request(marker: path, sessionId: session, runIDs: ids, writeID: writeID, hasLiveTarget: live)
        }
    }

    package static func hold(command id: String, under flag: URL) {
        guard let run = flag.fragment else { return }
        registry.withLock { $0.commands[sessionKey(flag), default: [:]][id] = run }
    }

    package static func release(command id: String, under flag: URL) {
        registry.withLock { runs in
            let key = sessionKey(flag)
            runs.commands[key]?[id] = nil
            if runs.commands[key]?.isEmpty == true { runs.commands[key] = nil }
        }
    }

    package static func request(on turn: Turn) throws -> Request {
        guard let entry = registration(on: turn) else {
            throw ToolFailureError("The turn has no Stop registration.", effects: .none)
        }
        return try request(dataRoot: turn.dataRoot, sessionId: entry.sessionId, runIDs: [entry.runId])
    }

    @concurrent package static func save(_ request: Request) async throws {
        try await settle {
            deliver(request)
            defer { complete(request) }
            try await persist(request)
        }
    }

    private static func deliver(_ request: Request) {
        let changed = registry.withLock { runs in
            let key = sessionKey(request.marker)
            var changed = false
            for id in request.runIDs where runs.inFlight[key]?[id]?.pendingWrites.contains(request.writeID) == true {
                if runs.inFlight[key]?[id]?.intent != .delivered {
                    runs.inFlight[key]?[id]?.intent = .delivered
                    changed = true
                }
            }
            return changed
        }
        if changed { NotificationCenter.default.post(Interruption()) }
    }

    private static func complete(_ request: Request) {
        let removed = registry.withLock { runs in
            let key = sessionKey(request.marker)
            var removed = false
            for id in request.runIDs {
                guard runs.inFlight[key]?[id]?.pendingWrites.remove(request.writeID) != nil else { continue }
                if runs.releaseSettled(key: key, runId: id) { removed = true }
            }
            return removed
        }
        if removed { NotificationCenter.default.post(InFlightDidChange()) }
    }

    private static func persist(_ request: Request) async throws {
        _ = try legacyContent(request.marker)
        for runID in request.runIDs {
            let path = stopRecord(sessions(containing: request.marker), runId: runID)
            try await DurableFiles.withFileLock(path) {
                if let saved = try savedSession(at: path) {
                    guard saved == request.sessionId else { throw CocoaError(.fileWriteFileExists) }
                    return
                }
                try DurableFiles.writeDataAtomicDurable(Data(request.sessionId.utf8), to: path)
            }
        }
    }

    package static func namedSession(dataRoot: URL, runId: String) throws -> String? {
        try savedSession(at: stopRecord(sessions(in: dataRoot), runId: runId))
    }

    private static func savedSession(at path: URL) throws -> String? {
        guard let content = try read(path) else { return nil }
        guard NativeAgentChatSessionID.isSafePathComponent(content) else { throw CocoaError(.fileReadCorruptFile) }
        return content
    }

    package static func watchedPaths(_ flag: URL) -> [URL] {
        let file = URL(fileURLWithPath: flag.path)
        guard let runId = flag.fragment else { return [file] }
        return [file, stopRecord(sessions(containing: file), runId: runId)]
    }

    public static func isRaised(_ flag: URL?) -> Bool {
        guard let flag else { return false }
        if readFailure(flag) != nil { return true }
        let file = URL(fileURLWithPath: flag.path)
        do {
            if try isStopped(file, runId: flag.fragment) { return true }
            guard let id = flag.fragment else { return false }
            return registry.withLock { $0.inFlight[sessionKey(flag)]?[id]?.intent == .delivered }
        } catch {
            let reason = "Stopped because a Stop record could not be read: \(error.localizedDescription). Repair the record before continuing."
            let firstReadFailure = registry.withLock { runs in
                guard let id = flag.fragment, runs.inFlight[sessionKey(flag)]?[id] != nil else { return true }
                guard runs.inFlight[sessionKey(flag)]?[id]?.readFailure == nil else { return false }
                runs.inFlight[sessionKey(flag)]?[id]?.readFailure = reason
                return true
            }
            if firstReadFailure { nativeLog("%@", reason, level: .error) }
            return true
        }
    }

    package static func isStopped(dataRoot: URL, sessionId: String, runId: String) throws -> Bool {
        try isStopped(marker(dataRoot: dataRoot, sessionId: sessionId), runId: runId)
    }

    private static func isStopped(_ file: URL, runId: String?) throws -> Bool {
        let content = try legacyContent(file)
        guard let runId else { return content != nil }
        if let content, content.isEmpty || content.split(separator: "\n").contains(where: { $0 == runId }) { return true }
        return try savedSession(at: stopRecord(sessions(containing: file), runId: runId)) == file.deletingLastPathComponent().lastPathComponent
    }

    package static func stoppedReason(dataRoot: URL, sessionId: String, runId: String) throws -> String? {
        try isStopped(dataRoot: dataRoot, sessionId: sessionId, runId: runId) ? "Stopped before restart" : nil
    }

    private static func legacyContent(_ path: URL) throws -> String? {
        try read(path)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func read(_ path: URL) throws -> String? {
        do { return try String(contentsOf: path, encoding: .utf8) }
        catch let error as CocoaError where error.isFileAbsent { return nil }
    }

    public static func readFailure(_ flag: URL?) -> String? {
        guard let flag, let id = flag.fragment else { return nil }
        return registry.withLock { $0.inFlight[sessionKey(flag)]?[id]?.readFailure }
    }

    private struct Runs {
        var inFlight: [String: [String: Entry]] = [:]
        var latest: [String: String] = [:]
        var commands: [String: [String: String]] = [:]
        var recent: [String] = []
        var restarting = false

        mutating func releaseSettled(key: String, runId: String) -> Bool {
            guard let entry = inFlight[key]?[runId], entry.settled, entry.pendingWrites.isEmpty else { return false }
            inFlight[key]?[runId] = nil
            if inFlight[key]?.isEmpty == true {
                inFlight[key] = nil
                recent.append(key)
                if recent.count > 256 { latest.removeValue(forKey: recent.removeFirst()) }
            }
            return true
        }
    }

    private static let registry = Mutex(Runs())
}
