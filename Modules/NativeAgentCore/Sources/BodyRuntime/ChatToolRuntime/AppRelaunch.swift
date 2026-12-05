import Darwin
import Synchronization
import MacNerves
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import MindCore
import SenseCore
import Dispatch
import DeskCore
// Blueprint: | `AppRelaunch.swift` | Wait for exit before relaunch; bound stalled settlement and quit. |

private final class RestartTurnChanges: Sendable {
    let stream: AsyncStream<Void>
    private let token: Mutex<NSObjectProtocol?>

    init() {
        let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        stream = events.stream
        token = Mutex(NotificationCenter.default.observeSynchronously(for: ChatCancelFlag.InFlightDidChange.self) {
            events.continuation.yield(())
        })
    }

    func cancel() {
        let held = token.withLock { token in
            defer { token = nil }
            return token
        }
        if let held { NotificationCenter.default.removeObserver(held) }
    }
}

public actor AppRelaunch {

    /// The cooldown prevents a model from restarting the app on every turn.
    public static let cooldownSeconds: TimeInterval = 600
    public static let terminateGraceSeconds: TimeInterval = 20
    public static let stalledTurnSeconds: TimeInterval = 60
    public static let shared = AppRelaunch()


    /// A new process session survives app/launchd teardown; /dev/null stdio avoids dead-parent pipes.
    private var spawnRelauncher: (@Sendable (_ argv: [String]) throws -> Void)?
    private var scheduleTerminate: (@Sendable (_ graceSeconds: TimeInterval) -> Void)?
    private let dataRoot = PersistenceCore.defaultDataRoot()
    private let currentPID = ProcessInfo.processInfo.processIdentifier

    private init() {}

    public func configure(
        scheduleTerminate: @escaping @Sendable (_ graceSeconds: TimeInterval) -> Void,
        spawnRelauncher: @escaping @Sendable (_ argv: [String]) throws -> Void
    ) {
        self.scheduleTerminate = scheduleTerminate
        self.spawnRelauncher = spawnRelauncher
    }


    private var auditDir: URL {
        dataRoot.appendingPathComponent("restart_audit", isDirectory: true)
    }
    private var stampURL: URL {
        auditDir.appendingPathComponent("last_restart.json")
    }


    public static func relauncherArgv(pid: Int32, appPath: String) -> [String] {
        exitObserverArgv(pid: pid, appPath: appPath)
    }

    private nonisolated static func exitObserverArgv(pid: Int32, appPath: String, receipt: Receipt? = nil) -> [String] {
        [Bundle.main.executablePath ?? appPath + "/Contents/MacOS/NativeAgentApp",
         "--nativeagent-relaunch-after-exit", String(pid), appPath]
            + (receipt.map { [$0.argument] } ?? [])
    }

    /// Called at the executable entry point, before single-instance admission. kqueue registration precedes the parent read, closing the exit race.
    public nonisolated static func runRelaunchHelperIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard args.dropFirst().first == "--nativeagent-relaunch-after-exit" else { return false }
        guard (4...5).contains(args.count), let pid = Int32(args[2]), pid > 1 else { return true }
        let queue = kqueue()
        guard queue >= 0 else { return true }
        defer { close(queue) }
        var change = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC),
                            flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT),
                            fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        let registered = unsafe kevent(queue, &change, 1, nil, 0, nil)
        // A detached child is adopted when its original parent exits. Never wait on a reused PID; registration errors while it lives abort.
        if getppid() == pid {
            guard registered == 0 else { return true }
            var event = kevent()
            while true {
                let count = unsafe kevent(queue, nil, 0, &event, 1, nil)
                if count < 0 && errno == EINTR { continue }
                guard count == 1, event.flags & UInt16(EV_ERROR) == 0,
                      event.fflags & UInt32(NOTE_EXIT) != 0 else { return true }
                break
            }
        }
        let open = ["/usr/bin/open", args[3]] + (args.count == 5 ? ["--args", Receipt.option, args[4]] : [])
        var argv: [UnsafeMutablePointer<CChar>?] = open.map { unsafe strdup($0) } + [nil]
        defer { for value in argv { unsafe free(value) } }
        unsafe execv("/usr/bin/open", &argv)
        return true
    }

    public static func appBundlePath() -> String {
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" { return bundle.path }
        return NSString(string: "~/Applications/NativeAgent.app").expandingTildeInPath
    }


    public func requestRestart(turn: Turn?, dataRoot: URL, reason: String, source: String) async -> JSONValue {
        let (envelope, armTerminate) = await requestRestartDeferringTerminate(turn: turn,
            dataRoot: dataRoot, reason: reason, source: source
        )
        armTerminate?()
        return envelope
    }

    /// The caller must invoke the returned termination closure after its send attempt, even if sending fails: the stamp and relauncher are already committed.
    public func requestRestartDeferringTerminate(turn: Turn?,
        dataRoot: URL, reason: String, source: String
    ) async -> (envelope: JSONValue, armTerminate: (@Sendable () -> Void)?) {
        guard !Task.isCancelled else { return (await Self.stopped(), nil) }
        // Require both platform hooks before spawning: opening an app that cannot exit would falsely claim a restart.
        guard let scheduleTerminate, let spawnRelauncher else {
            let missing = [
                self.scheduleTerminate == nil ? "scheduleTerminate" : nil,
                self.spawnRelauncher == nil ? "spawnRelauncher" : nil,
            ].compactMap { $0 }.joined(separator: ", ")
            return (.object([
                "status": .string("failed"),
                "tool": .string("restart_app"),
                "reason": .string("restart_unavailable"),
                "detail": .string("Restart wiring is missing: \(missing)."),
                "effects": .string("none"),
                "remedy": Repair.why(owner: "NativeAgent", tap: "Quit NativeAgent and open it again",
                    instruction: "This process cannot restart itself (no app-launch restart hooks). Ask the user to quit and reopen NativeAgent."),
            ]), nil)
        }

        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveReason = trimmedReason.isEmpty ? "unspecified" : trimmedReason
        let runId = UUID().uuidString
        let appPath = Self.appBundlePath()
        let receipt = Receipt(runID: runId, turn: turn, action: "app.restart", dataRoot: dataRoot)
        let argv = Self.exitObserverArgv(pid: currentPID, appPath: appPath, receipt: receipt)

        // Snapshot actor state into lets — withFileLock's body is @Sendable and must not touch actor-isolated members.
        let auditDir = self.auditDir
        let stampURL = self.stampURL
        let spawn = spawnRelauncher
        let pid = self.currentPID
        let cooldown = Self.cooldownSeconds
        let grace = Self.stalledTurnSeconds
        let originRun = turn?.run

        // Lock cooldown-read through stamp-write so concurrent requests cannot both restart the app.
        let result: JSONValue
        do {
            result = try await SwiftNativePersistenceCore.withFileLock(stampURL, life: turn?.enclosingCall) {
                guard !Task.isCancelled else { return await Self.stopped() }
                // Read the clock under the lock so elapsed time includes any wait for a prior restart.
                let requestedAt = Date()

                // Future stamps still cool down: clock skew must not permit repeated restarts.
                let lastRestartAt: Date?
                do {
                    lastRestartAt = try Self.readStampDate(stampURL)
                } catch {
                    return .object(SwiftToolDispatcher.builderFailureFields(error,
                        tool: "restart_app", reason: "stamp_read_failed", effects: .none,
                        owner: stampURL.path,
                        instruction: "Preserve the restart stamp and repair its reported storage or firedAt error. No restart was scheduled."))
                }
                if let last = lastRestartAt {
                    let elapsed = requestedAt.timeIntervalSince(last)
                    if elapsed < cooldown {
                        let detail = elapsed < 0
                            ? """
                                The last restart stamp (\(NativeTimestampFormat.plainZulu(last))) is in the future relative to now — cross-process \
                                race or clock skew. Treating as cooling-down; refusing to restart.
                                """
                            : "A restart called through app fired \(Int(elapsed))s ago; refusing to restart again within \(Int(cooldown))s."
                        return .object([
                            "status": .string("failed"),
                            "tool": .string("restart_app"),
                            "reason": .string("cooldown"),
                            "retryAfterSeconds": .double(Double((cooldown - elapsed).rounded(.up))),
                            "lastRestartAt": .string(NativeTimestampFormat.plainZulu(last)),
                            "detail": .string(detail),
                        ])
                    }
                }

                guard !Task.isCancelled else { return await Self.stopped() }

                // Persist the audit before committing a restart so repeated app bounces remain diagnosable.
                let auditURL = auditDir.appendingPathComponent("\(runId).json")
                var auditEntry: [String: Any] = [
                    "toolName": "restart_app",
                    "runId": runId,
                    "requestedAt": NativeTimestampFormat.plainZulu(requestedAt),
                    "reason": effectiveReason,
                    "source": source,
                    "pid": Int(pid),
                    "appPath": appPath,
                    "relauncherArgv": argv,
                    "stalledTurnSeconds": grace,
                    "cooldownSeconds": cooldown,
                ]
                // Omit missing values instead of placing Swift Optionals in JSONSerialization dictionaries.
                if let last = lastRestartAt {
                    auditEntry["lastRestartAt"] = NativeTimestampFormat.plainZulu(last)
                }
                do {
                    try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
                    let data = try JSONSerialization.data(withJSONObject: auditEntry, options: [.prettyPrinted, .sortedKeys])
                    try data.write(to: auditURL)
                } catch {
                    return .object(SwiftToolDispatcher.builderFailureFields(error,
                        tool: "restart_app", reason: "audit_write_failed", effects: .unknown,
                        owner: auditURL.path,
                        instruction: "Repair the restart receipt's reported storage error; preserve any partial receipt. No restart was scheduled."))
                }

                guard !Task.isCancelled else { return await Self.stopped(auditURL: auditURL) }
                // Publish the cooldown only after its audit is durable and immediately before committing the restart.
                let stampEntry: [String: Any] = [
                    "firedAt": NativeTimestampFormat.plainZulu(requestedAt),
                    "runId": runId,
                    "reason": effectiveReason,
                    "source": source,
                ]
                do {
                    let data = try JSONSerialization.data(withJSONObject: stampEntry, options: [.prettyPrinted, .sortedKeys])
                    try data.write(to: stampURL)
                } catch {
                    var fields = SwiftToolDispatcher.builderFailureFields(error,
                        tool: "restart_app", reason: "stamp_write_failed", effects: .unknown,
                        owner: stampURL.path,
                        instruction: """
                            Repair the restart stamp's reported storage error without inventing a restart time. The audit was saved; no restart was \
                            scheduled.
                            """)
                    fields["audit_path"] = .string(auditURL.path)
                    return .object(fields)
                }

                guard !Task.isCancelled else {
                    return await Self.stopped(auditURL: auditURL, stampURL: stampURL)
                }
                do {
                    try await receipt.begin(turn: turn, auditURL: auditURL)
                } catch {
                    let settlement = await Self.recordUnscheduled(
                        outcome: "receipt_write_failed", auditURL: auditURL, stampURL: stampURL)
                    if let settlement { return settlement }
                    return .object(SwiftToolDispatcher.builderFailureFields(error,
                        tool: "restart_app", reason: "receipt_write_failed", effects: .none,
                        owner: receipt.id, instruction: "Repair the launch receipt storage. The relauncher was not started."))
                }
                do {
                    try Task.checkCancellation()
                    try spawn(argv)
                } catch {
                    let stopped = error is CancellationError
                    await receipt.endBeforeLaunch(stopped: stopped)
                    if stopped { return await Self.stopped(auditURL: auditURL, stampURL: stampURL) }
                    let settlement = await Self.recordUnscheduled(
                        outcome: "relauncher_spawn_failed", auditURL: auditURL, stampURL: stampURL)
                    if let settlement { return settlement }
                    var fields = SwiftToolDispatcher.builderFailureFields(error,
                        tool: "restart_app", reason: "relauncher_spawn_failed", effects: .unknown,
                        owner: "restart relauncher at \(argv[0]); stamp at \(stampURL.path)",
                        instruction: "Repair the relauncher's reported launch error. The audit and unscheduled stamp were saved; no termination was scheduled.")
                    fields["audit_path"] = .string(auditURL.path)
                    return .object(fields)
                }

                return .object(receipt.pending(auditURL: auditURL).merging([
                    "tool": .string("restart_app"),
                    "note": .string("""
                        Quit will be requested after this turn settles. If it stalls for \(Int(grace))s, the app exits with an explicit unfinished outcome. A \
                        detached relauncher reopens \(appPath) once the old process has exited.
                        """),
                    "reason": .string(effectiveReason),
                    "source": .string(source),
                    "stalledTurnSeconds": .double(grace),
                    "audit_path": .string(auditURL.path),
                ]) { _, value in value })
            }
        } catch is CancellationError {
            return (await Self.stopped(), nil)
        } catch {
            return (.object(SwiftToolDispatcher.builderFailureFields(error,
                tool: "restart_app", reason: "lock_failed", effects: .none,
                owner: stampURL.path,
                instruction: "Repair the restart lock's reported storage error; preserve the stamp. No restart was scheduled.")), nil)
        }

        if result.objectValue?["world"] == .string("settling") {
            return (result, {
                Task.detached {
                    if let originRun {
                        let changes = RestartTurnChanges()
                        defer { changes.cancel() }
                        do {
                            try await BoundedWait.run(seconds: grace, reason: "restart originating turn \(originRun) settlement",
                                                       deadlines: OperationDeadlines()) { _ in
                                var iterator = changes.stream.makeAsyncIterator()
                                while ChatCancelFlag.inFlightRunIDs().contains(originRun) {
                                    try Task.checkCancellation()
                                    guard await iterator.next() != nil else { throw CancellationError() }
                                }
                            }
                        } catch {
                            FileHandle.standardError.write(Data("[restart] originating turn \(originRun) did not settle: \(error); exiting unfinished\n".utf8))
                        }
                    }
                    scheduleTerminate(0)
                }
            })
        }
        return (result, nil)
    }


    private static func stopped(auditURL: URL? = nil, stampURL: URL? = nil) async -> JSONValue {
        if let failure = await recordUnscheduled(outcome: "stopped", auditURL: auditURL, stampURL: stampURL) {
            return failure
        }
        var fields: [String: JSONValue] = [
            "status": .string("stopped"), "tool": .string("restart_app"),
            "reason": .string("cancelled"), "effects": .string("none"),
            "detail": .string("Stopped before scheduling a restart; any produced audit evidence was saved."),
        ]
        if let auditURL { fields["audit_path"] = .string(auditURL.path) }
        return .object(fields)
    }

    /// Settlement is owed even when Stop arrived after the audit or stamp write.
    private static func recordUnscheduled(outcome: String, auditURL: URL?, stampURL: URL?) async -> JSONValue? {
        await settle {
            for url in [auditURL, stampURL].compactMap({ $0 }) {
                do {
                    guard case .object(var fields) = try JSONValue.parse(Data(contentsOf: url)) else {
                        throw NSError(domain: "AppRestartCoordinator", code: 2,
                            userInfo: [NSLocalizedDescriptionKey: "Restart evidence at \(url.path) is not an object."])
                    }
                    fields["outcome"] = .string(outcome)
                    fields["restartScheduled"] = .bool(false)
                    try JSONValue.object(fields).serializedData(pretty: true).write(to: url, options: .atomic)
                } catch {
                    var fields = SwiftToolDispatcher.builderFailureFields(error,
                        tool: "restart_app", reason: "restart_settlement_failed", effects: .unknown,
                        owner: url.path,
                        instruction: "Preserve the restart evidence and repair its reported settlement error. No termination was scheduled.")
                    if let auditURL { fields["audit_path"] = .string(auditURL.path) }
                    return .object(fields)
                }
            }
            return nil
        }
    }

    private static func readStampDate(_ url: URL) throws -> Date? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // lstat observes the stamp entry itself, including a dangling symlink. Only confirmed absence bootstraps; preserve every other read failure.
            var info = stat()
            guard unsafe lstat(url.path, &info) != 0, errno == ENOENT else { throw error }
            return nil
        }
        guard case .object(let obj) = try JSONValue.parse(data),
              case .string(let fired)? = obj["firedAt"],
              let date = NativeTimestampFormat.parsePlainISO8601(fired) else {
            throw NSError(domain: "AppRestartCoordinator", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Restart stamp at \(url.path) must be an object with a valid ISO-8601 firedAt timestamp."])
        }
        if let scheduled = obj["restartScheduled"] {
            guard case .bool(let scheduled) = scheduled else {
                throw NSError(domain: "AppRestartCoordinator", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Restart stamp at \(url.path) has an invalid restartScheduled field."])
            }
            if !scheduled { return nil }
        }
        return date
    }
}

extension AppRelaunch {
    static let receiptObligation = "launch"

    static func receiptTool(_ tool: String, action: String?) -> String? {
        ["restart_app", "install_app"].first { name in
            tool == name || (tool == "app" && action != nil && ToolNameAliases.appAction(name) == action)
        }
    }

    struct Receipt: Sendable {
        static let option = "--nativeagent-launch-receipt"
        static let runSource = "launch.run"
        static let processSource = "launch.process"
        static let auditSource = "launch.audit"
        let id: String
        let runID: String
        let action: String
        let dataRoot: URL
        private let cause: String?

        init(runID: String, turn: Turn?, action: String, dataRoot: URL) {
            let dispatch = turn?[ChatToolDispatchTracer.LaunchAct.self]
            self.id = dispatch?.receipt ?? UUID().uuidString.lowercased()
            self.runID = runID
            self.action = action
            self.dataRoot = dataRoot
            self.cause = dispatch?.cause ?? turn?.id
        }

        init?(argument: String, action: String, dataRoot: URL) {
            guard let ids = Self.parseArgument(argument) else { return nil }
            self.id = ids.id
            self.runID = ids.runID
            self.action = action
            self.dataRoot = dataRoot
            self.cause = nil
        }

        var argument: String { id + ":" + runID }

        static func parseArgument(_ argument: String) -> (id: String, runID: String)? {
            let ids = argument.components(separatedBy: ":")
            guard ids.count == 2, ids.allSatisfy({ UUID(uuidString: $0) != nil }) else { return nil }
            return (ids[0], ids[1])
        }

        func pending(auditURL: URL) -> [String: JSONValue] {
            ["status": .string("pending"), "world": .string("settling"), "runId": .string(runID),
             "dispatch_receipt_id": .string(id), "left_behind": Self.leftBehind(auditURL.path)]
        }

        static func leftBehind(_ auditPath: String) -> JSONValue {
            .object(["audit_path": .string(auditPath)])
        }

        func begin(turn: Turn?, auditURL: URL) async throws {
            var evidence: [Experience.Ref] = [
                .init(source: Self.runSource, id: runID),
                .init(source: Self.processSource, id: String(ProcessInfo.processInfo.processIdentifier)),
                .init(source: Self.auditSource, id: auditURL.path),
            ]
            if turn?[ChatToolDispatchTracer.LaunchAct.self] != nil { evidence.append(.init(source: "detail", id: id)) }
            if let session = turn?.verifiedSessionID { evidence.append(.init(source: "conversation", id: session)) }
            try await ExperienceStore.at(dataRoot).begin(Experience(id: id, kind: .act,
                cause: cause.map { [$0] } ?? [], evidence: evidence,
                owes: [AppRelaunch.receiptObligation: .init(to: action)], steeredBy: turn?.steeringStamp() ?? []), durable: true)
        }

        func endBeforeLaunch(stopped: Bool) async {
            await endHandoff(stopped: stopped, beforeLaunch: true, effects: .none,
                detail: stopped ? "Stop ended the handoff before the helper started." : "The launch helper could not start.")
        }

        func endHandoff(stopped: Bool, beforeLaunch: Bool, effects: Experience.Effects, detail: String) async {
            await settle {
                do {
                    let store = ExperienceStore.at(dataRoot)
                    guard let act = try await store.experience(id), act.kind == .act,
                          act.evidence.contains(.init(source: Self.runSource, id: runID)),
                          let launch = act.owes[AppRelaunch.receiptObligation], launch.to == action else {
                        throw ToolFailureError("The helper could not match its launch receipt.", effects: .unknown)
                    }
                    guard !launch.phase.isSettled else { return }
                    var changes: [ExperienceStore.Change] = [.progress(detail)]
                    if beforeLaunch {
                        changes += [.outcome(.init(domain: action, status: stopped ? "stopped" : "failed", effects: effects)),
                                    .letGo(key: AppRelaunch.receiptObligation, reason: stopped ? .cancelled : .failed)]
                    }
                    try await store.append(changes, to: id, durable: true)
                } catch {
                    ModuleLog.app("[launch] Could not settle receipt %@: %@", id, error.localizedDescription)
                }
            }
        }
    }

    static func advanceReceiptAtLaunch(dataRoot: URL, build: NativeAgentBuildIdentity) async throws {
        let args = CommandLine.arguments
        guard args.dropFirst().first == Receipt.option else { return }
        let store = ExperienceStore.at(dataRoot)
        let pid = ProcessInfo.processInfo.processIdentifier
        guard args.count == 3, let ids = Receipt.parseArgument(args[2]),
              let act = try await store.experience(ids.id), act.kind == .act, let launch = act.owes[receiptObligation],
              act.evidence.contains(.init(source: Receipt.runSource, id: ids.runID)),
              let originalPID = act.evidence.first(where: { $0.source == Receipt.processSource }).flatMap({ Int32($0.id) }),
              originalPID > 1, originalPID != pid else {
            throw ToolFailureError("The replacement process could not match the original launch receipt.", effects: .unknown)
        }
        guard !launch.phase.isSettled else { return }
        let once = "app.launch:" + ids.runID
        let happening: Happening
        if let saved = try await store.experience("happening:" + once) {
            guard saved.kind == .happening, let recorded = saved.happening else {
                throw ToolFailureError("The recorded launch happening has no body.", effects: .unknown)
            }
            _ = try launchProof(recorded, act: act, action: launch.to, once: once)
            happening = recorded
        } else {
            if let reason = build.unavailableReason {
                try await store.append([.progress(reason)], to: act.id, durable: true)
                return
            }
            let proof: JSONValue = .object(["pid": .int(Int64(pid)), "build": SwiftToolDispatcher.buildStamp(identity: build)])
            happening = Happening(.body, subject: act.id, door: launch.to,
                words: "running build \(build.build)", once: once, shows: try proof.serialize(pretty: false))
        }
        try await Attention.postChecked(happening, dataRoot: dataRoot)
        try await store.append([
            .outcome(.init(domain: launch.to, status: "observed", effects: .occurred)),
            .obligation(key: receiptObligation, phase: .accepted, evidence: .init(source: "happening", id: happening.id)),
        ], to: act.id, durable: true)
    }

    static func receiptFields(_ act: Experience, store: ExperienceStore) -> [String: JSONValue] {
        guard let launch = act.owes[receiptObligation],
              let runID = act.evidence.first(where: { $0.source == Receipt.runSource })?.id else { return [:] }
        var fields: [String: JSONValue] = ["runId": .string(runID), "world": .string("settling")]
        if let audit = act.evidence.first(where: { $0.source == Receipt.auditSource }) {
            fields["left_behind"] = Receipt.leftBehind(audit.id)
        }
        guard launch.phase == .accepted else {
            if let reason = act.progress ?? (launch.phase == .letGo ? "The launch obligation closed without replacement evidence." : nil) {
                fields["world"] = .string("unknown")
                fields["world_reason"] = .string(reason)
            }
            return fields
        }
        fields["world"] = .string("unknown")
        do {
            guard let ref = launch.evidence, ref.source == "happening",
                  let saved = try store.recordedExperience(ref.id), saved.kind == .happening,
                  let happening = saved.happening, happening.id == ref.id else {
                throw ToolFailureError("The receipt has no linked launch happening.", effects: .unknown)
            }
            let proof = try launchProof(happening, act: act, action: launch.to, once: "app.launch:" + runID)
            fields["world"] = .string("observed")
            fields["pid"] = proof["pid"]
            fields["build"] = proof["build"]
            fields["happening_id"] = .string(ref.id)
        } catch {
            fields["world_reason"] = .string("The replacement launch evidence could not be read: " + error.localizedDescription)
        }
        return fields
    }

    private static func launchProof(_ happening: Happening, act: Experience, action: String, once: String) throws -> [String: JSONValue] {
        guard happening.kind == .body, happening.subject == act.id, happening.door == action, happening.once == once,
              let originalPID = act.evidence.first(where: { $0.source == Receipt.processSource }).flatMap({ Int64($0.id) }), originalPID > 1,
              let shows = happening.shows, let proof = try JSONValue.parse(Data(shows.utf8)).objectValue,
              case .int(let pid)? = proof["pid"], pid > 1, pid != originalPID,
              let build = proof["build"]?.objectValue, build["build"]?.stringValue?.isEmpty == false,
              build["sourceContentID"]?.stringValue?.isEmpty == false, build["unavailableReason"] == .null else {
            throw ToolFailureError("The launch happening does not prove a replacement PID and running build for this receipt.", effects: .unknown)
        }
        return proof
    }

    public nonisolated static func relaunchApp(
        bundlePath: String = Bundle.main.bundlePath,
        pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        terminate: () -> Void,
        onSpawnFailure: (Error) -> Void
    ) {
        do {
            try spawnDetached(argv: exitObserverArgv(pid: pid, appPath: bundlePath))
        } catch {
            onSpawnFailure(error)
            return
        }
        terminate()
    }

    @discardableResult
    public nonisolated static func spawnDetached(argv: [String]) throws -> pid_t {
        guard let executable = argv.first, !executable.isEmpty else {
            throw NSError(domain: "AppRestartCoordinator", code: Int(EINVAL),
                userInfo: [NSLocalizedDescriptionKey: "Detached spawn requires a nonempty executable argument."])
        }

        var fileActions: posix_spawn_file_actions_t?
        unsafe posix_spawn_file_actions_init(&fileActions)
        defer { unsafe posix_spawn_file_actions_destroy(&fileActions) }
        for fd: Int32 in 0...2 {
            unsafe posix_spawn_file_actions_addopen(&fileActions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0)
        }

        var attr: posix_spawnattr_t?
        unsafe posix_spawnattr_init(&attr)
        defer { unsafe posix_spawnattr_destroy(&attr) }
        unsafe posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))

        let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { unsafe strdup($0) } + [nil]
        defer { for p in cArgs where p != nil { unsafe free(p) } }
        let cEnvironment: [UnsafeMutablePointer<CChar>?] = ManagedProcess.agentEnvironment().map { unsafe strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for p in cEnvironment where p != nil { unsafe free(p) } }

        var childPID: pid_t = 0
        let rc = unsafe posix_spawn(&childPID, executable, &fileActions, &attr, cArgs, cEnvironment)
        guard rc == 0 else {
            throw NSError(
                domain: "AppRestartCoordinator",
                code: Int(rc),
                userInfo: [NSLocalizedDescriptionKey: "posix_spawn(\(executable)) failed: \(unsafe String(cString: strerror(rc)))"]
            )
        }
        // Reap the helper if quitting is refused; register observation before reading to close the exit race.
        let spawnedPID = childPID
        let exit = DispatchSource.makeProcessSource(identifier: spawnedPID, eventMask: .exit, queue: .global(qos: .utility))
        exit.setEventHandler {
            var status: Int32 = 0
            while unsafe waitpid(spawnedPID, &status, 0) < 0 && errno == EINTR { }
            exit.cancel()
            exit.setEventHandler(handler: nil)
        }
        exit.resume()
        var status: Int32 = 0
        let reaped = unsafe waitpid(spawnedPID, &status, WNOHANG)
        if reaped == spawnedPID || (reaped < 0 && errno == ECHILD) {
            exit.cancel()
            exit.setEventHandler(handler: nil)
        }
        return childPID
    }
}
