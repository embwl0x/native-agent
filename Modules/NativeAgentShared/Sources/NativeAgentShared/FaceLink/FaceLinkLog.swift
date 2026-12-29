import Foundation
import Darwin
import Synchronization
import os
// Blueprint: | `FaceLinkLog.swift` | Body and face link record of the recent past, turned over at 32 MiB; identities, and names and failures redacted where they enter, no payloads; lines built off main, the ones waiting written together, and the window's last main-thread work note |

public final class FaceLinkLog: Sendable {
    public enum Role: String, Sendable { case body, face }
    private let writer: FaceLogWriter
    private let drain: Task<Void, Error>

    private init(writer: FaceLogWriter, onError: @escaping @Sendable (any Error) async -> Void) {
        self.writer = writer
        drain = Task { try await writer.drain(onError: onError) }
    }

    deinit { writer.finish() }

    public func record(_ line: String) { writer.enqueue { line } }

    public func record(_ line: @escaping @Sendable () -> String) { writer.enqueue(line) }

    public func close(finalLine: String? = nil) async throws {
        writer.finish(finalLine)
        try await drain.value
    }

    @concurrent public static func open(dataRoot: URL, role: Role,
                                       onError: @escaping @Sendable (any Error) async -> Void = { _ in }) async throws -> FaceLinkLog {
        let directory = dataRoot.appendingPathComponent("diagnostics", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("FaceLink.log")
        let descriptor = unsafe Darwin.open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else {
            throw WireFailure(code: "face_log_open_failed", message: "The \(role.rawValue) could not open its link record.",
                cause: "POSIX \(errno): \(url.path)", effects: .none)
        }
        let writer = FaceLogWriter(handle: FileHandle(fileDescriptor: descriptor, closeOnDealloc: true), url: url, role: role)
        return FaceLinkLog(writer: writer, onError: onError)
    }
}

private actor FaceLogWriter {
    private typealias Line = (at: Date, text: @Sendable () -> String)
    private struct Backlog {
        var lines: [Line] = []
        var dropped = 0
        var finished = false
    }
    private nonisolated let signal = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private nonisolated let backlog = Mutex(Backlog())
    private static let waitingLines = 256
    private static let bound: off_t = 32 << 20
    let handle: FileHandle
    let url: URL
    let previous: URL
    let role: FaceLinkLog.Role

    init(handle: FileHandle, url: URL, role: FaceLinkLog.Role) {
        self.handle = handle
        self.url = url
        previous = url.deletingLastPathComponent().appendingPathComponent("FaceLink.previous.log")
        self.role = role
    }

    nonisolated func enqueue(_ line: @escaping @Sendable () -> String) {
        let now = Date()
        backlog.withLock { state in
            guard !state.finished else { return }
            if state.lines.count < Self.waitingLines { state.lines.append((now, line)) } else { state.dropped += 1 }
        }
        signal.continuation.yield()
    }

    nonisolated func finish(_ finalLine: String? = nil) {
        let now = Date()
        backlog.withLock { state in
            guard !state.finished else { return }
            state.finished = true
            if let finalLine { state.lines.append((now, { finalLine })) }
        }
        signal.continuation.finish()
    }

    private nonisolated func take() -> [Line] {
        backlog.withLock { state in
            var lines = state.lines
            let dropped = state.dropped
            if dropped > 0 {
                let line: Line = (Date(), { "dropped lines=\(dropped)" })
                lines.insert(line, at: min(Self.waitingLines, lines.count))
            }
            state.lines = []
            state.dropped = 0
            return lines
        }
    }

    func drain(onError: @Sendable (any Error) async -> Void) async throws {
        for await _ in signal.stream {
            do { try record(take()) }
            catch {
                ModuleLog.app("[face] link record failed: %@", error.localizedDescription, level: .error)
                await onError(error)
            }
        }
        var appendError: (any Error)?
        do { try record(take()) }
        catch {
            ModuleLog.app("[face] link record failed: %@", error.localizedDescription, level: .error)
            appendError = error
        }
        do { try handle.close() }
        catch where appendError != nil {
            ModuleLog.app("[face] link record close failed: %@", error.localizedDescription, level: .error)
        }
        if let appendError { throw appendError }
    }

    private func record(_ lines: [Line]) throws {
        guard !lines.isEmpty else { return }
        let bytes = lines.reduce(into: Data()) { $0.append(encoded($1.text(), at: $1.at)) }
        let descriptor = handle.fileDescriptor
        try lock(LOCK_SH, "could not lock its link record to write")
        defer { flock(descriptor, LOCK_UN) }
        try handle.write(contentsOf: bytes)
        guard try size() > Self.bound else { return }
        try lock(LOCK_EX, "wrote its lines but could not lock its link record to turn it over")
        guard try size() > Self.bound else { return }
        try turnOver()
    }

    private func turnOver() throws {
        let kept = keepPrevious()
        guard ftruncate(handle.fileDescriptor, 0) == 0 else {
            throw wireFailure("face_log_turnover_failed", "wrote its lines but could not turn over its link record", errno)
        }
        switch kept {
        case nil: try write("record.turned_over previous=" + previous.lastPathComponent)
        case let cause?: try write("record.turned_over previous_not_kept cause=" + cause)
        }
    }

    private func keepPrevious() -> String? {
        if unsafe unlink(previous.path) != 0 {
            let code = errno
            if code != ENOENT { return "remove \(previous.lastPathComponent) POSIX \(code)" }
        }
        guard unsafe copyfile(url.path, previous.path, nil, copyfile_flags_t(COPYFILE_CLONE_FORCE)) == 0 else {
            let code = errno
            return "copy to \(previous.lastPathComponent) POSIX \(code)"
        }
        return nil
    }

    private func write(_ line: String) throws { try handle.write(contentsOf: encoded(line, at: Date())) }

    private func encoded(_ line: String, at date: Date) -> Data {
        let stamp = date.ISO8601Format(.init(includingFractionalSeconds: true))
        let prefix = "\(stamp) pid=\(ProcessInfo.processInfo.processIdentifier) role=\(role.rawValue) "
        let line = line.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
        return Data((prefix + line + "\n").utf8)
    }

    private func lock(_ operation: Int32, _ what: String) throws(WireFailure) {
        guard flock(handle.fileDescriptor, operation) == 0 else { throw wireFailure("face_log_lock_failed", what, errno) }
    }

    private func size() throws(WireFailure) -> off_t {
        var status = stat()
        guard unsafe fstat(handle.fileDescriptor, &status) == 0 else {
            throw wireFailure("face_log_size_failed", "wrote its lines but could not read its link record's size", errno)
        }
        return status.st_size
    }

    private func wireFailure(_ code: String, _ what: String, _ number: Int32) -> WireFailure {
        WireFailure(code: code, message: "The \(role.rawValue) \(what).", cause: "POSIX \(number): \(url.path)", effects: .none)
    }
}

extension FaceLinkLog {
    public enum Work: Sendable {
        case opening
        case feed([FaceKey], pages: [(now: PartFaceSnapshot, was: PartFaceSnapshot?)])
        case mount(page: String)
        case transcript(version: Int)
        case act(String)
    }

    public enum Moving: String, Sendable { case move, size, glide, appear, fold, scroll }

    @MainActor public static var during: Work?
    @MainActor public private(set) static var moving: Moving?

    @MainActor public static func moves(_ what: Moving) { if moving == nil { moving = what } }

    @MainActor public static func passBegins() { (during, moving) = (nil, nil) }

    nonisolated public static func work(_ work: Work?) -> String {
        switch work {
        case nil: return "unmarked"
        case .opening?: return "opening"
        case .feed(let frame, let pages)?:
            let changed = pages.map { $0.now.changes(since: $0.was) }
            return "feed keys=" + Set(frame.map { Self.key($0) }).sorted().joined(separator: ",")
                + (changed.isEmpty ? "" : " changed=" + TurnSecretRedactor.redactText(changed.joined(separator: ";")))
        case .mount(let page)?: return "mount page=" + TurnSecretRedactor.redactText(page)
        case .transcript(let version)?: return "transcript version=\(version)"
        case .act(let act)?: return "act " + act
        }
    }

    nonisolated public static func name<T>(_ value: T) -> String {
        Mirror(reflecting: value).children.first?.label ?? String(describing: value)
    }

    nonisolated public static func key(_ key: FaceKey) -> String {
        switch key {
        case .sessions: "sessions"
        case .session(let session): "session session=" + session
        case .sessionNavigation: "sessionNavigation"
        case .sessionSearch: "sessionSearch"
        case .page(let page): "page=" + TurnSecretRedactor.redactText(page)
        case .pageTitle(let page): "pageTitle=" + TurnSecretRedactor.redactText(page)
        case .turn(let session): "turn session=" + session
        case .turns: "turns"
        case .counts: "counts"
        case .settings: "settings"
        case .inspector: "inspector"
        case .inspectorReplay: "inspectorReplay"
        case .layout: "layout"
        case .conversation(let session): "conversation session=" + session
        case .agentScreen: "agentScreen"
        case .palette: "palette"
        case .palettePassages: "palettePassages"
        case .deskDiagnostics: "deskDiagnostics"
        case .workDetail: "workDetail"
        case .contacts: "contacts"
        case .contactThread: "contactThread"
        case .helpers: "helpers"
        case .helperRuns: "helperRuns"
        case .makeShelf: "makeShelf"
        case .makePreview: "makePreview"
        case .senseView: "senseView"
        case .knowledgeGraph: "knowledgeGraph"
        case .cognition: "cognition"
        case .contextFlowHealth: "contextFlowHealth"
        case .mood: "mood"
        case .run: "run"
        case .onboarding: "onboarding"
        case .contextReceipt: "contextReceipt"
        case .macControl: "macControl"
        case .voice: "voice"
        case .readAloud: "readAloud"
        case .unsentSpeech: "unsentSpeech"
        case .microphone: "microphone"
        }
    }

    nonisolated public static func act(_ act: FaceAct) -> String {
        switch act {
        case .attach(let version): return "attach version=\(version)"
        case .frameApplied(let epoch, let sequence, let barriers):
            return "frameApplied epoch=\(epoch) sequence=\(sequence) barriers=" + barriers.map(\.uuidString).joined(separator: ",")
        case .cancelRequest(let request): return "cancelRequest request=\(request)"
        case .createConversation(let session): return "createConversation session=" + session
        case .selectConversation(let session, _): return "selectConversation session=" + session
        case .readConversation(let ask):
            let place = switch ask.reaching {
            case .message(let message)?: " message=" + message
            case .row(let row)?: " row=\(row)"
            case nil: ""
            }
            return "readConversation session=\(ask.session) stretches=\(ask.stretches.count)\(place) holding=\(ask.holding.count) base=\(ask.base?.revision.count.description ?? "-")"
        case .readSittings(let session): return "readSittings session=" + session
        case .observe(let id, let demand):
            let key: String
            switch demand {
            case .key(let value): key = Self.key(value)
            case .composer(let session): key = "composer session=" + session
            case .pageAhead(let page): key = "ahead page=" + TurnSecretRedactor.redactText(page)
            case .line(let page): key = "line page=" + TurnSecretRedactor.redactText(page)
            default: key = name(demand)
            }
            return "observe id=\(id) slot=\(key)"
        case .pageSight(let id, let seen): return "pageSight id=\(id) seen=\(seen)"
        case .unobserve(let id): return "unobserve id=\(id)"
        default: return name(act)
        }
    }

    nonisolated public static func feed(_ batch: FaceBatch) -> String {
        let keys = batch.values.keys.map { key($0) }.sorted().joined(separator: ",")
        var identities: [String] = []
        for value in batch.values.values {
            if let now = value.base as? ConversationFace, let revision = now.revision {
                identities.append("revision=\(revision.count) life=\(revision.life)")
            }
            if let settings = value.base as? SettingsFace {
                identities.append("composers=" + settings.providers.sessions.keys.sorted().joined(separator: ","))
            }
        }
        return "feed sequence=\(batch.sequence) keys=\(keys)" + (identities.isEmpty ? "" : " " + identities.sorted().joined(separator: " "))
    }

    nonisolated public static func reply(_ reply: FaceActReply) -> String {
        switch reply {
        case .cancelled: return "cancelled effects=none"
        case .failed(let error), .refused(let error): return name(reply) + " " + failure(error)
        case .conversation(let answer):
            if let edits = answer.changes {
                return "conversation revision=\(answer.revision.count) removed=\(edits.removed.count) inserted=\(edits.inserted.count) rows=\(answer.rows.count)"
            }
            let stretches = answer.stretches.map { "\($0.apart)+\($0.order.count)" }.joined(separator: ",")
            return "conversation revision=\(answer.revision.count) stretches=\(stretches) rows=\(answer.rows.count)"
        case .sittings(let sittings): return "sittings count=\(sittings.count)"
        case .committed(let result):
            return "committed" + (result.publicationFailure.map { " publicationFailure " + failure($0) } ?? "")
        case .card(let result):
            return "card" + (result.failure.map { " failure " + failure($0) } ?? "")
        case .pageOutcome(let result):
            return "pageOutcome" + (result.failure.map { " failure " + failure($0) } ?? "")
        default: return name(reply)
        }
    }

    nonisolated public static func reply(_ reply: FaceReply) -> String {
        switch reply {
        case .failed(let error), .refused(let error): return name(reply) + " " + failure(error)
        default: return name(reply)
        }
    }

    nonisolated public static func failure(_ error: any Error) -> String {
        if let error = error as? WireFailure {
            return TurnSecretRedactor.redactText("code=\(error.code) message=\(error.message) cause=\(error.cause ?? "none") effects=\(error.effects)")
        }
        var parts = ["type=\(String(reflecting: type(of: error)))"]
        var current: NSError? = error as NSError
        var seen: Set<ObjectIdentifier> = []
        while let cause = current, seen.insert(ObjectIdentifier(cause)).inserted {
            parts.append("domain=\(cause.domain) code=\(cause.code) message=\(cause.localizedDescription)")
            current = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return TurnSecretRedactor.redactText(parts.joined(separator: " underlying="))
    }
}
