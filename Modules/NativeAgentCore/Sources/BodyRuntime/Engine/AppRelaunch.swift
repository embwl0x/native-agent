import Darwin
import MacNerves
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import MindCore
import SenseCore
import Dispatch
import DeskCore
// Blueprint: | `AppRelaunch.swift` | Wait for exit before relaunch, opening behind a window that still stands so it keeps the keys; request quit when the originating turn settles or stalls. |

public actor AppRelaunch {
    public enum RestartOutcome: Sendable {
        case pending(receiptID: String, fields: [String: JSONValue], armTerminate: @Sendable () -> Void)
        case cooldown(duration: TimeInterval, retryAfterSeconds: Double, lastRestartAt: Date, detail: String)
        case failed(reason: String, detail: String, fields: [String: JSONValue])
        case stopped(reason: String, detail: String, fields: [String: JSONValue])

        var envelope: JSONValue {
            switch self {
            case .pending(_, let fields, _):
                return .object(fields)
            case .failed(let reason, let detail, var fields), .stopped(let reason, let detail, var fields):
                fields["reason"] = .string(reason)
                fields["detail"] = .string(detail)
                return .object(fields)
            case .cooldown(_, let retryAfterSeconds, let lastRestartAt, let detail):
                return .object([
                    "status": .string("failed"), "tool": .string("restart_app"), "reason": .string("cooldown"),
                    "retryAfterSeconds": .double(retryAfterSeconds),
                    "lastRestartAt": .string(NativeTimestampFormat.plainZulu(lastRestartAt)), "detail": .string(detail),
                ])
            }
        }
    }

    private static func failed(_ evidence: [String: JSONValue]) -> RestartOutcome {
        var fields = evidence
        guard case .string(let reason)? = fields.removeValue(forKey: "reason"),
              case .string(let detail)? = fields.removeValue(forKey: "detail") else {
            return .failed(reason: "invalid_restart_failure_receipt", detail: "The restart failure receipt is missing a reason or detail.",
                           fields: evidence)
        }
        return .failed(reason: reason, detail: detail, fields: fields)
    }

    public static let cooldownSeconds: TimeInterval = 600
    public static let terminateGraceSeconds: TimeInterval = 20
    public static let stalledTurnSeconds: TimeInterval = 60
    public static let shared = AppRelaunch()


    private var spawnRelauncher: (@Sendable (_ argv: [String]) throws -> Void)?
    private var scheduleTerminate: (@Sendable () -> Void)?
    private let dataRoot = PersistenceCore.defaultDataRoot()
    private let currentPID = ProcessInfo.processInfo.processIdentifier

    private init() {}

    public func configure(
        scheduleTerminate: @escaping @Sendable () -> Void,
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


    public static func openAfterExit(_ app: URL) throws {
        let executable = Bundle(url: app)?.executableURL ?? app.appendingPathComponent("Contents/MacOS/NativeAgentApp")
        _ = try spawnDetached(argv: [executable.path, "--nativeagent-relaunch-after-exit", String(ProcessInfo.processInfo.processIdentifier), app.path])
    }

    private nonisolated static func exitObserverArgv(pid: Int32, appPath: String, receipt: Receipt? = nil) -> [String] {
        [Bundle.main.executablePath ?? appPath + "/Contents/MacOS/NativeAgentApp",
         "--nativeagent-relaunch-after-exit", String(pid), appPath]
            + (receipt.map { [$0.argument] } ?? [])
    }

    public nonisolated static func runRelaunchHelperIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard args.dropFirst().first == "--nativeagent-relaunch-after-exit" else { return false }
        guard (4...5).contains(args.count), let pid = Int32(args[2]), pid > 1 else { return true }
        let queue = kqueue()
        guard queue >= 0 else { return true }
        defer { close(queue) }
        var change = unsafe kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC),
                            flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT),
                            fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        let registered = unsafe kevent(queue, &change, 1, nil, 0, nil)
        if getppid() == pid {
            guard registered == 0 else { return true }
            var event = unsafe kevent()
            while true {
                let count = unsafe kevent(queue, nil, 0, &event, 1, nil)
                if count < 0 && errno == EINTR { continue }
                guard count == 1, unsafe event.flags & UInt16(EV_ERROR) == 0,
                      unsafe event.fflags & UInt32(NOTE_EXIT) != 0 else { return true }
                break
            }
        }
        let window = WindowProcess.executable(in: URL(fileURLWithPath: args[3], isDirectory: true))
        var open = ["/usr/bin/open"]
        if !WindowProcess.standing(from: window, under: pid).isEmpty { open.append("-g") }
        open.append(args[3])
        if args.count == 5 { open += ["--args", Receipt.option, args[4]] }
        var argv: [UnsafeMutablePointer<CChar>?] = unsafe open.map { unsafe strdup($0) } + [nil]
        defer { for unsafe value in unsafe argv { unsafe free(value) } }
        unsafe execv("/usr/bin/open", &argv)
        return true
    }

    public static func appBundlePath() -> String {
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" { return bundle.path }
        return NSString(string: "~/Applications/NativeAgent.app").expandingTildeInPath
    }


    public func requestRestart(turn: Turn?, dataRoot: URL, reason: String, source: String) async -> JSONValue {
        let outcome = await requestRestartDeferringTerminate(turn: turn,
            dataRoot: dataRoot, reason: reason, source: source
        )
        if case .pending(_, _, let armTerminate) = outcome { armTerminate() }
        return outcome.envelope
    }

    public func requestRestartDeferringTerminate(turn: Turn?,
        dataRoot: URL, reason: String, source: String
    ) async -> RestartOutcome {
        guard !Task.isCancelled else { return await Self.stopped() }
        guard let scheduleTerminate, let spawnRelauncher else {
            let missing = [
                self.scheduleTerminate == nil ? "scheduleTerminate" : nil,
                self.spawnRelauncher == nil ? "spawnRelauncher" : nil,
            ].compactMap { $0 }.joined(separator: ", ")
            return .failed(reason: "restart_unavailable", detail: "Restart wiring is missing: \(missing).", fields: [
                "status": .string("failed"),
                "tool": .string("restart_app"),
                "effects": .string("none"),
                "remedy": Repair.why(owner: "NativeAgent", tap: "Quit NativeAgent and open it again",
                    instruction: "This process cannot restart itself (no app-launch restart hooks). Ask the user to quit and reopen NativeAgent."),
            ])
        }

        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveReason = trimmedReason.isEmpty ? "unspecified" : trimmedReason
        let runId = UUID().uuidString
        let appPath = Self.appBundlePath()
        let receipt = Receipt(runID: runId, turn: turn, action: "app.restart", dataRoot: dataRoot)
        let argv = Self.exitObserverArgv(pid: currentPID, appPath: appPath, receipt: receipt)

        let auditDir = self.auditDir
        let stampURL = self.stampURL
        let spawn = spawnRelauncher
        let pid = self.currentPID
        let cooldown = Self.cooldownSeconds

        do {
            return try await DurableFiles.withFileLock(stampURL, life: turn?.enclosingCall) {
                guard !Task.isCancelled else { return await Self.stopped() }
                let requestedAt = Date()

                let lastRestartAt: Date?
                do {
                    lastRestartAt = try Self.readStampDate(stampURL)
                } catch {
                    return Self.failed(ToolDispatcher.builderFailureFields(error,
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
                        return .cooldown(duration: cooldown, retryAfterSeconds: (cooldown - elapsed).rounded(.up),
                                         lastRestartAt: last, detail: detail)
                    }
                }

                guard !Task.isCancelled else { return await Self.stopped() }

                let auditURL = auditDir.appendingPathComponent("\(runId).json")
                if let failure = await Self.recordRequest(at: requestedAt, lastRestartAt: lastRestartAt,
                    auditURL: auditURL, stampURL: stampURL, runId: runId, effectiveReason: effectiveReason,
                    source: source, pid: pid, appPath: appPath, argv: argv) { return failure }
                return await Self.launch(receipt, turn: turn, auditURL: auditURL, stampURL: stampURL, appPath: appPath,
                    argv: argv, spawn: spawn, scheduleTerminate: scheduleTerminate)
            }
        } catch is CancellationError {
            return await Self.stopped()
        } catch {
            return Self.failed(ToolDispatcher.builderFailureFields(error,
                tool: "restart_app", reason: "lock_failed", effects: .none,
                owner: stampURL.path,
                instruction: "Repair the restart lock's reported storage error; preserve the stamp. No restart was scheduled."))
        }
    }

    private static func recordRequest(
        at requestedAt: Date, lastRestartAt: Date?, auditURL: URL, stampURL: URL, runId: String,
        effectiveReason: String, source: String, pid: Int32, appPath: String, argv: [String]
    ) async -> RestartOutcome? {
        var auditEntry: [String: Any] = [
            "toolName": "restart_app",
            "runId": runId,
            "requestedAt": NativeTimestampFormat.plainZulu(requestedAt),
            "reason": effectiveReason,
            "source": source,
            "pid": Int(pid),
            "appPath": appPath,
            "relauncherArgv": argv,
            "stalledTurnSeconds": stalledTurnSeconds,
            "cooldownSeconds": cooldownSeconds,
        ]
        if let last = lastRestartAt {
            auditEntry["lastRestartAt"] = NativeTimestampFormat.plainZulu(last)
        }
        do {
            try FileManager.default.createDirectory(at: auditURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: auditEntry, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: auditURL)
        } catch {
            return Self.failed(ToolDispatcher.builderFailureFields(error,
                tool: "restart_app", reason: "audit_write_failed", effects: .unknown,
                owner: auditURL.path,
                instruction: "Repair the restart receipt's reported storage error; preserve any partial receipt. No restart was scheduled."))
        }

        guard !Task.isCancelled else { return await Self.stopped(auditURL: auditURL) }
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
            var fields = ToolDispatcher.builderFailureFields(error,
                tool: "restart_app", reason: "stamp_write_failed", effects: .unknown,
                owner: stampURL.path,
                instruction: """
                    Repair the restart stamp's reported storage error without inventing a restart time. The audit was saved; no restart was \
                    scheduled.
                    """)
            fields["audit_path"] = .string(auditURL.path)
            return Self.failed(fields)
        }

        return nil
    }

    private static func launch(
        _ receipt: Receipt, turn: Turn?, auditURL: URL, stampURL: URL, appPath: String, argv: [String],
        spawn: @Sendable ([String]) throws -> Void, scheduleTerminate: @escaping @Sendable () -> Void
    ) async -> RestartOutcome {
        let originRun = turn?.run
        let grace = stalledTurnSeconds
        guard !Task.isCancelled else {
            return await Self.stopped(auditURL: auditURL, stampURL: stampURL)
        }
        do {
            try await receipt.begin(turn: turn, auditURL: auditURL)
        } catch {
            let settlement = await Self.recordUnscheduled(
                outcome: "receipt_write_failed", auditURL: auditURL, stampURL: stampURL)
            if let settlement { return settlement }
            return Self.failed(ToolDispatcher.builderFailureFields(error,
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
            var fields = ToolDispatcher.builderFailureFields(error,
                tool: "restart_app", reason: "relauncher_spawn_failed", effects: .unknown,
                owner: "restart relauncher at \(argv[0]); stamp at \(stampURL.path)",
                instruction: "Repair the relauncher's reported launch error. The audit and unscheduled stamp were saved; no termination was scheduled.")
            fields["audit_path"] = .string(auditURL.path)
            return Self.failed(fields)
        }

        let fields = receipt.pending(AppLaunchPending(note: """
            Quit is requested when this turn settles, or after \(Int(grace))s if it has not. Quit stops turns in flight and waits for them and \
            resident work to settle before the process exits; the app log names each owner quit is waiting on. A detached relauncher reopens \
            \(appPath) once the old process has exited.
            """, runId: receipt.runID, auditPath: auditURL.path))
        return .pending(receiptID: receipt.id, fields: fields, armTerminate: {
            Self.terminateAfterSettlement(originRun: originRun, grace: grace, scheduleTerminate: scheduleTerminate)
        })
    }

    private static func terminateAfterSettlement(
        originRun: String?, grace: TimeInterval, scheduleTerminate: @escaping @Sendable () -> Void
    ) {
        Task.detached {
            if let originRun {
                do {
                    try await BoundedWait.run(seconds: grace, reason: "restart originating turn \(originRun) settlement",
                                               deadlines: OperationDeadlines()) { _ in
                        let changes = EventDeadlinePhysiology.storeAndFileEvents(paths: [],
                            notifications: [ChatCancelFlag.InFlightDidChange.name])
                        var iterator = changes.makeAsyncIterator()
                        while ChatCancelFlag.inFlightRunIDs().contains(originRun) {
                            try Task.checkCancellation()
                            guard await iterator.next() != nil else { throw CancellationError() }
                        }
                    }
                } catch {
                    FileHandle.standardError.write(Data("[restart] originating turn \(originRun) did not settle: \(error); requesting quit anyway\n".utf8))
                }
            }
            scheduleTerminate()
        }
    }

    private static func stopped(auditURL: URL? = nil, stampURL: URL? = nil) async -> RestartOutcome {
        if let failure = await recordUnscheduled(outcome: "stopped", auditURL: auditURL, stampURL: stampURL) {
            return failure
        }
        var fields: [String: JSONValue] = [
            "status": .string("stopped"), "tool": .string("restart_app"),
            "effects": .string("none"),
        ]
        if let auditURL { fields["audit_path"] = .string(auditURL.path) }
        return .stopped(reason: "cancelled", detail: "Stopped before scheduling a restart; any produced audit evidence was saved.", fields: fields)
    }

    private static func recordUnscheduled(outcome: String, auditURL: URL?, stampURL: URL?) async -> RestartOutcome? {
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
                    var fields = ToolDispatcher.builderFailureFields(error,
                        tool: "restart_app", reason: "restart_settlement_failed", effects: .unknown,
                        owner: url.path,
                        instruction: "Preserve the restart evidence and repair its reported settlement error. No termination was scheduled.")
                    if let auditURL { fields["audit_path"] = .string(auditURL.path) }
                    return Self.failed(fields)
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

        func pending(_ launch: AppLaunchPending) -> [String: JSONValue] {
            let receipt: [String: JSONValue] = ["status": .string("pending"), "world": .string("settling"),
                "dispatch_receipt_id": .string(id), "left_behind": Self.leftBehind(launch.auditPath)]
            do { return try launch.fields().merging(receipt) { own, _ in own } }
            catch { return receipt.merging(["note": .string(launch.note)]) { own, _ in own } }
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
        if let saved = try await store.experience(Happening.id(once: once)) {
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
            let proof: JSONValue = .object(["pid": .int(Int64(pid)), "build": ToolDispatcher.buildStamp(identity: build)])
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

        let cArgs: [UnsafeMutablePointer<CChar>?] = unsafe argv.map { unsafe strdup($0) } + [nil]
        defer { for unsafe p in unsafe cArgs where unsafe p != nil { unsafe free(p) } }
        let cEnvironment: [UnsafeMutablePointer<CChar>?] = unsafe ManagedProcess.agentEnvironment().map { unsafe strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for unsafe p in unsafe cEnvironment where unsafe p != nil { unsafe free(p) } }

        var childPID: pid_t = 0
        let rc = unsafe posix_spawn(&childPID, executable, &fileActions, &attr, cArgs, cEnvironment)
        guard rc == 0 else {
            throw NSError(
                domain: "AppRestartCoordinator",
                code: Int(rc),
                userInfo: [NSLocalizedDescriptionKey: "posix_spawn(\(executable)) failed: \(unsafe String(cString: strerror(rc)))"]
            )
        }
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
