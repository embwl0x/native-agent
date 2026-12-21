import Foundation
import Darwin
import Synchronization
import os
// Blueprint: | `FaceLinkLog.swift` | Body and face link record of the recent past, turned over at 32 MiB; identities and redacted failures, no payloads; lines built off main and the window's last main-thread work note |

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
    private nonisolated let buffer = AsyncStream<(Date, @Sendable () -> String)>.makeStream(bufferingPolicy: .bufferingOldest(256))
    private nonisolated let backlog = Mutex<(dropped: Int, final: (Date, String)?)>((0, nil))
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
        backlog.withLock { state in
            if state.dropped > 0 {
                state.dropped += 1
            } else if case .dropped = buffer.continuation.yield((Date(), line)) {
                state.dropped = 1
            }
        }
    }

    nonisolated func finish(_ finalLine: String? = nil) {
        backlog.withLock { state in
            if let finalLine { state.final = (Date(), finalLine) }
            buffer.continuation.finish()
        }
    }

    func drain(onError: @Sendable (any Error) async -> Void) async throws {
        for await (date, line) in buffer.stream {
            backlog.withLock { state in
                let dropped = state.dropped
                if dropped > 0, case .enqueued = buffer.continuation.yield((Date(), { "dropped lines=\(dropped)" })) {
                    state.dropped = 0
                }
            }
            do { try record(line(), at: date) }
            catch {
                ModuleLog.app("[face] link record failed: %@", error.localizedDescription, level: .error)
                await onError(error)
            }
        }
        let state = backlog.withLock { $0 }
        var appendError: (any Error)?
        func append(_ line: String, at date: Date) {
            do { try record(line, at: date) }
            catch {
                ModuleLog.app("[face] link record failed: %@", error.localizedDescription, level: .error)
                appendError = error
            }
        }
        if state.dropped > 0 { append("dropped lines=\(state.dropped)", at: Date()) }
        if let (date, line) = state.final { append(line, at: date) }
        do { try handle.close() }
        catch where appendError != nil {
            ModuleLog.app("[face] link record close failed: %@", error.localizedDescription, level: .error)
        }
        if let appendError { throw appendError }
    }

    private func record(_ line: String, at date: Date) throws {
        let line = TurnSecretRedactor.redactText(line).replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        let descriptor = handle.fileDescriptor
        try lock(LOCK_SH, "could not lock its link record to write")
        defer { flock(descriptor, LOCK_UN) }
        try write(line, at: date)
        guard try size() > Self.bound else { return }
        try lock(LOCK_EX, "wrote its line but could not lock its link record to turn it over")
        guard try size() > Self.bound else { return }
        try turnOver()
    }

    private func turnOver() throws {
        let kept = keepPrevious()
        guard ftruncate(handle.fileDescriptor, 0) == 0 else {
            throw wireFailure("face_log_turnover_failed", "wrote its line but could not turn over its link record", errno)
        }
        switch kept {
        case nil: try write("record.turned_over previous=" + previous.lastPathComponent)
        case let cause?: try write("record.turned_over previous_not_kept cause=" + cause)
        }
    }

    private func keepPrevious() -> String? {
        if unlink(previous.path) != 0 {
            let code = errno
            if code != ENOENT { return "remove \(previous.lastPathComponent) POSIX \(code)" }
        }
        guard copyfile(url.path, previous.path, nil, copyfile_flags_t(COPYFILE_CLONE_FORCE)) == 0 else {
            let code = errno
            return "copy to \(previous.lastPathComponent) POSIX \(code)"
        }
        return nil
    }

    private func write(_ line: String, at date: Date = Date()) throws {
        let stamp = date.ISO8601Format(.init(includingFractionalSeconds: true))
        let prefix = "\(stamp) pid=\(ProcessInfo.processInfo.processIdentifier) role=\(role.rawValue) "
        try handle.write(contentsOf: Data((prefix + line + "\n").utf8))
    }

    private func lock(_ operation: Int32, _ what: String) throws(WireFailure) {
        guard flock(handle.fileDescriptor, operation) == 0 else { throw wireFailure("face_log_lock_failed", what, errno) }
    }

    private func size() throws(WireFailure) -> off_t {
        var status = stat()
        guard unsafe fstat(handle.fileDescriptor, &status) == 0 else {
            throw wireFailure("face_log_size_failed", "wrote its line but could not read its link record's size", errno)
        }
        return status.st_size
    }

    private func wireFailure(_ code: String, _ what: String, _ number: Int32) -> WireFailure {
        WireFailure(code: code, message: "The \(role.rawValue) \(what).", cause: "POSIX \(number): \(url.path)", effects: .none)
    }
}

extension FaceLinkLog {
    public enum Work: Sendable {
        case feed([FaceKey], changed: [String] = [])
        case mount(page: String)
        case transcript(script: UUID)
        case act(String)
    }

    @MainActor public static var during: Work?

    nonisolated public static func work(_ work: Work?) -> String {
        switch work {
        case nil: return "unmarked"
        case .feed(let frame, let changed)?:
            return "feed keys=" + Set(frame.map { Self.key($0) }).sorted().joined(separator: ",")
                + (changed.isEmpty ? "" : " changed=" + changed.joined(separator: ";"))
        case .mount(let page)?: return "mount page=" + page
        case .transcript(let script)?: return "transcript script=\(script)"
        case .act(let act)?: return "act " + act
        }
    }

    nonisolated public static func name<T>(_ value: T) -> String {
        Mirror(reflecting: value).children.first?.label ?? String(describing: value)
    }

    nonisolated public static func key(_ key: FaceKey) -> String {
        switch key {
        case .transcript(let session): "transcript session=" + session
        case .sessions: "sessions"
        case .session(let session): "session session=" + session
        case .sessionNavigation: "sessionNavigation"
        case .sessionSearch: "sessionSearch"
        case .page(let page): "page=" + page
        case .pageTitle(let page): "pageTitle=" + page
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
        case .deskPalette: "deskPalette"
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
        }
    }

    nonisolated public static func act(_ act: FaceAct) -> String {
        switch act {
        case .attach(let version): return "attach version=\(version)"
        case .frameApplied(let epoch, let sequence, let barriers):
            return "frameApplied epoch=\(epoch) sequence=\(sequence) barriers=" + barriers.map(\.uuidString).joined(separator: ",")
        case .cancelRequest(let request): return "cancelRequest request=\(request)"
        case .selectConversation(let session, _): return "selectConversation session=" + session
        case .openTranscriptReader(let request):
            return "openTranscriptReader session=\(request.session) presentation=\(request.presentation) " + geometry(request.geometry)
        case .resizeTranscriptReader(let value): return "resizeTranscriptReader " + geometry(value)
        case .releaseTranscriptReader(let reader): return "releaseTranscriptReader reader=\(reader)"
        case .transcriptReceipt(let reader, let receipt):
            let detail: String
            switch receipt {
            case .applied(let script), .painted(let script), .rejected(let script, _): detail = " script=\(script)"
            case .earlier(let command): detail = " command=\(command)"
            case .rebase, .revealed: detail = ""
            }
            return "transcriptReceipt reader=\(reader) receipt=\(name(receipt))" + detail
        case .observe(let id, let demand):
            let key: String
            switch demand {
            case .key(let value): key = Self.key(value)
            case .composer(let session): key = "composer session=" + session
            case .pageAhead(let page): key = "ahead page=" + page
            default: key = name(demand)
            }
            return "observe id=\(id) slot=\(key)"
        case .unobserve(let id): return "unobserve id=\(id)"
        default: return name(act)
        }
    }

    nonisolated private static func geometry(_ value: TranscriptReaderGeometry) -> String {
        "reader=\(value.reader) width=\(value.width) height=\(value.viewportHeight) scale=\(value.scale) blocks=\(value.viewport.count)"
    }

    nonisolated public static func feed(_ batch: FaceBatch) -> String {
        let keys = batch.values.keys.map { key($0) }.sorted().joined(separator: ",")
        var identities: [String] = []
        for value in batch.values.values {
            if let transcript = value.base as? TranscriptFace {
                for (reader, script) in transcript.readers {
                    identities.append("reader=\(reader) script=\(script.id) base=\(script.base?.uuidString ?? "nil")")
                }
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
        case .committed(let result):
            return "committed" + (result.publicationFailure.map { " publicationFailure " + failure($0) } ?? "")
        case .card(let result):
            return "card" + (result.failure.map { " failure " + failure($0) } ?? "")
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
            return "code=\(error.code) message=\(error.message) cause=\(error.cause ?? "none") effects=\(error.effects)"
        }
        var parts = ["type=\(String(reflecting: type(of: error)))"]
        var current: NSError? = error as NSError
        var seen: Set<ObjectIdentifier> = []
        while let cause = current, seen.insert(ObjectIdentifier(cause)).inserted {
            parts.append("domain=\(cause.domain) code=\(cause.code) message=\(cause.localizedDescription)")
            current = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return parts.joined(separator: " underlying=")
    }
}
