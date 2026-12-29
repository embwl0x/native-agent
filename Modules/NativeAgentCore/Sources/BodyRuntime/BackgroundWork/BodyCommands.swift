import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `BodyCommands.swift` | One run through launch, live output, Stop and return to the starting conversation. Keep recent endings with the times for Make |

actor BodyCommands {
    static let shared = BodyCommands()

    private struct Command: Sendable {
        let name: String
        let session: String?
        let root: URL
        let tool: String
        let work: ToolDispatcher.SubprocessWork
        let output: ToolDispatcher.InvokeOutputCapture
        let flag: URL?
        let owner: String?
        let cwd: String
        let began = Date()
        let ended = ScopedWaiter()
        var result: JSONValue?
        var kept: Happening?
        var stopped = false
    }
    private var commands: [String: Command] = [:]
    var ran: [Ran] = []

    static let firstLook = 5, chatWait = 30

    static func wait(_ seconds: Int, turn: Turn) -> Int {
        turn.reach.isCode || ChatToolSessionInjection.currentSession(turn: turn) == nil ? seconds : min(chatWait, seconds)
    }

    func run(_ id: String, command words: String, tool: String, cwd: String, turn: Turn, waiting seconds: Int,
             output: ToolDispatcher.InvokeOutputCapture, work: ToolDispatcher.SubprocessWork, body: @escaping @Sendable () async -> JSONValue) async -> JSONValue {
        let session = ChatToolSessionInjection.currentSession(turn: turn), root = turn.dataRoot
        let name = ToolDispatcher.builderAuditText(TurnTraceRedactor.redactText(words)).split(whereSeparator: \.isNewline).first.map { String($0.prefix(120)) } ?? tool
        let flag = turn.cancelFlagPath ?? ChatCancelFlag.stop(on: turn)
        let command = Command(name: name, session: session, root: root, tool: tool, work: work, output: output,
                              flag: flag, owner: ProviderToolResultRecoveryStore.resultOwner(turn: turn), cwd: cwd)
        let ended = command.ended
        commands[id] = command
        let key = ActThings.Command(text: words, cwd: cwd)
        let paths = turn[ActThings.Command.self][key] ?? key.paths()
        if let steps = turn[ChatToolDispatchTracer.ActSteps.self], steps.id == turn.act {
            let launch = ActThings.Launch(paths)
            steps.command.withLock { $0 = launch }
        }
        began(Ran(id: id, session: session, root: root, words: words, paths: paths, began: command.began))
        if Task.isCancelled { work.stop() }
        Task.detached(priority: .utility) { await self.land(id, await body()) }
        let budget = OperationWaitBudget().capped(seconds: Double(seconds))
        await withTaskCancellationHandler {
            await ended.park(budget: budget.capped(seconds: Double(Self.firstLook)))
            if !Task.isCancelled, work.live {
                let outputState = output.hasOutput ? "I have some output." : "I haven’t seen any output yet."
                await turn.notices?("command.running", "I’m still running the command. " + outputState)
                if !budget.expired { await ended.park(budget: budget) }
            }
        } onCancel: { work.stop() }
        if work.live, ChatCancelFlag.hasStopIntent(flag) { stop(id) }
        if commands[id]?.result == nil, Task.isCancelled || !work.live || commands[id]?.stopped == true {
            await settle { await ended.park() }
        }
        if let result = commands[id]?.result {
            commands[id] = nil
            return result
        }
        let steer = PeerDataTaint.carried(turn: turn), access = turn.fileAccessCeiling
        var kept = Happening(.returned, subject: Self.subject + id, door: Self.subject + id,
            words: "I lost the ending of this command when the app closed: " + name,
            once: Self.subject + id, route: session, peers: steer.sources, elevated: steer.elevated, whose: [],
            shows: "run_id \(id) in \(TurnTraceRedactor.redactText(cwd)). Check its effects before repeating it.", cause: turn.id,
            taskAccess: access.modes.isEmpty ? nil : access)
        kept.ownWork = turn.ownWork
        commands[id]?.kept = kept
        var unsaved: String?
        do { try Self.write(kept, id: id, root: root) }
        catch { unsaved = "I couldn’t save its return across a restart. " + TurnTraceRedactor.redactText(error.localizedDescription) }
        if let flag {
            ChatCancelFlag.hold(command: id, under: flag)
            Task {
                defer { ChatCancelFlag.release(command: id, under: flag) }
                do {
                    try await TurnEngine.untilStopped(flag) {
                        await ended.park()
                        try Task.checkCancellation()
                    }
                } catch {
                    if ChatCancelFlag.hasStopIntent(flag) { self.stop(id) }
                }
            }
        }
        return await Self.progress(id, command, stopping: false, unsaved: unsaved)
    }

    func follow(_ id: String, stop: Bool, tool: String, turn: Turn) async -> JSONValue {
        let session = ChatToolSessionInjection.currentSession(turn: turn)
        if commands[id]?.work.live != true, let session, var ending = ran.last(where: { $0.id == id && $0.root == turn.dataRoot && $0.session == session })?.ending,
           ending.tool == tool {
            if stop { ending.detail = "No live command to stop. " + (ending.detail ?? "") }
            return ending.told(status: "ok", ["effects": .string("none"), WhoseWords.key: .array([.string(WhoseWords.command)])])
        }
        guard let command = commands[id], command.kept != nil, command.root == turn.dataRoot,
              let session, session == command.session, command.tool == tool else {
            return ChatToolOutcome.failure(error: ToolFailureError(
                "I found no live or recent run here for that shell. Check the run_id and use the same shell and conversation that launched it.",
                effects: .none, code: "command_not_live", status: .refused), tool: tool, effects: ToolFailureError.Effects.none)
        }
        if !command.work.live || command.result != nil {
            return ProcessRun(detail: "The command is settling. Its ending will arrive here. No need to poll or repeat.",
                cwd: command.cwd, runId: id, tool: tool, ran: true).told(status: "running", ["effects": .string("none")])
        }
        if stop {
            guard !Task.isCancelled, !ChatCancelFlag.hasStopIntent(turn.cancelFlagPath) else {
                return ChatToolOutcome.failure(error: CancellationError(), tool: tool, effects: ToolFailureError.Effects.none)
            }
            command.work.stop()
        }
        return await Self.progress(id, command, stopping: stop)
    }

    @concurrent private static func progress(_ id: String, _ command: Command, stopping: Bool, unsaved: String? = nil) async -> JSONValue {
        let waited = max(0, Int(-command.began.timeIntervalSinceNow))
        let processes = command.work.processes, output = command.output.soFar
        let words = stopping ? "I requested Stop. The ending will come here."
            : "I’ll get the ending here. No need to poll or repeat. Use run_id for live output or add stop:true."
        return ProcessRun(detail: [words, unsaved].compactMap(\.self).joined(separator: " "), stdoutSoFar: output.stdout, stderrSoFar: output.stderr, processes: processes,
            waitedSeconds: waited, cwd: command.cwd, truncated: output.truncated ? true : nil,
            runId: id, tool: command.tool, ran: true)
            .told(status: "running", ["effects": .string("unknown"), "execution": .string("executed")])
    }

    static let subject = "command:"

    private func land(_ id: String, _ result: JSONValue) async {
        guard let command = commands[id] else { return }
        commands[id]?.result = result
        let fields = result.objectValue ?? [:]
        let ending: String
        if fields["reason"] == .string("process_termination_incomplete") { ending = "has no confirmed ending" }
        else if fields["status"] == .string("stopped") { ending = "stopped" }
        else if case .int(let signal)? = fields["signal"] { ending = "ended by signal \(signal)" }
        else if case .int(let code)? = fields["exit_code"] { ending = "ended with exit \(code)" }
        else { ending = fields["status"]?.stringValue ?? "has no confirmed ending" }
        let detail = "My command \(ending): " + command.name
        if let index = ran.lastIndex(where: { $0.id == id }) { ran[index].ended = Date() }
        let shows = command.kept == nil ? nil : await Self.returnedOutput(id, command, fields: fields)
        if let index = ran.lastIndex(where: { $0.id == id }) {
            ran[index].ending = ProcessRun(exitCode: fields["exit_code"]?.exactIntegerValue, signal: fields["signal"]?.exactIntegerValue,
                detail: detail + (shows.map { "\n" + $0 } ?? ""), cwd: command.cwd, runId: id, tool: command.tool, ran: fields["ran"] == .bool(true))
        }
        guard var happening = command.kept, let shows else {
            command.ended.resume()
            return
        }
        let stopped = commands[id]?.stopped == true || ChatCancelFlag.hasStopIntent(command.flag)
        let ownWork = happening.ownWork
        happening = Happening(.returned, subject: happening.subject, door: happening.door, words: detail,
            once: happening.once, route: happening.route, peers: happening.peers, elevated: happening.elevated, whose: [WhoseWords.command],
            shows: shows, settled: stopped, cause: happening.cause, taskAccess: happening.taskAccess)
        happening.ownWork = ownWork
        do { try Self.write(happening, id: id, root: command.root) }
        catch { nativeLog("[commands] could not persist the ending of %@: %@", id, error.localizedDescription) }
        await Self.deliver(happening, at: Self.file(id, root: command.root), root: command.root)
        commands[id] = nil
        command.ended.resume()
        if WorkConversation.handle(command.session) != nil { await NativeAgentEngine.forRoot(command.root).pages.refresh(page: "desk") }
    }

    @concurrent private static func returnedOutput(_ id: String, _ command: Command, fields: [String: JSONValue]) async -> String {
        let folder = TurnTraceRedactor.redactText(command.cwd)
        var header = "run_id \(id), \(clock(command.began)) to \(clock(Date())), in \(folder.suffix(200))"
        if fields["truncated"] == .bool(true) { header += "\nCaptured output truncated." }
        var parts: [String] = []
        var answer = fields
        let printed = command.output.ended
        let said: [(key: String, words: String?)] = [("detail", fields["detail"]?.stringValue), ("audit_error", fields["audit_error"]?.stringValue),
                                                     ("stdout", printed.stdout), ("stderr", printed.stderr)]
        for (key, words) in said {
            guard let words, !words.isEmpty else { continue }
            let safe = ToolDispatcher.InvokeOutputCapture.safe(words)
            answer[key] = .string(safe)
            parts.append(key + "\n" + safe)
        }
        let whole = ([header] + parts).joined(separator: "\n")
        guard whole.count > Happening.showsLimit else { return whole }
        do {
            answer[WhoseWords.key] = .array([.string(WhoseWords.command)])
            let receipt = try await ProviderToolResultPage.retain(.object(answer), tool: command.tool, root: command.root, owner: command.owner)
            header += "\nresult.page result_handle \(receipt.handle)"
            if receipt.omittedBytes > 0 { header += " (\(receipt.omittedBytes) bytes omitted)" }
        } catch {
            let reason = TurnTraceRedactor.redactText(error.localizedDescription)
            header += "\nI couldn’t keep the full answer. \(reason.prefix(200))"
        }
        let room = max(0, (Happening.showsLimit - header.count) / max(1, parts.count) - 1)
        return ([header] + parts.map { text in
            guard text.count > room else { return text }
            let head = room / 4
            return String(text.prefix(head)) + "\n…\n" + String(text.suffix(max(0, room - head - 3)))
        }).joined(separator: "\n")
    }

    func running(in session: String, dataRoot: URL) -> [String] {
        commands.values.filter { $0.kept != nil && $0.session == session && $0.root == dataRoot }.map(\.name).sorted()
    }

    func stop(in session: String, dataRoot: URL) {
        for (id, command) in commands where command.session == session && command.root == dataRoot {
            stop(id)
        }
    }

    private func stop(_ id: String) {
        guard let command = commands[id], !command.stopped, command.result == nil else { return }
        commands[id]?.stopped = true
        command.work.stop()
        if var kept = command.kept {
            kept.settled = true
            do { try Self.write(kept, id: id, root: command.root) }
            catch { nativeLog("[commands] could not save Stop for %@: %@", id, error.localizedDescription) }
        }
    }

    func leave(_ dataRoot: URL) async {
        let held = commands.values.filter { $0.root == dataRoot }
        held.forEach { $0.work.stop() }
        for command in held { await command.ended.park() }
    }

    private static func deliver(_ happening: Happening, at url: URL, root: URL) async {
        do {
            try await Attention.postChecked(happening, dataRoot: root)
            do { try FileManager.default.removeItem(at: url) }
            catch CocoaError.fileNoSuchFile {}
        } catch { nativeLog("[commands] %@: %@", url.lastPathComponent, error.localizedDescription) }
    }

    func resume(_ dataRoot: URL) async {
        let saved: [URL]
        do { saved = try FileManager.default.contentsOfDirectory(at: Self.folder(dataRoot), includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return }
        catch { return nativeLog("[commands] saved results could not be read: %@", error.localizedDescription) }
        for url in saved where url.pathExtension == "json" && commands[url.deletingPathExtension().lastPathComponent] == nil {
            do {
                let happening = try JSONDecoder().decode(Happening.self, from: Data(contentsOf: url))
                await Self.deliver(happening, at: url, root: dataRoot)
            } catch { nativeLog("[commands] a saved command's end could not be read: %@", error.localizedDescription) }
        }
    }

    private static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .standard) }
    private static func folder(_ root: URL) -> URL { root.appendingPathComponent("agents/commands", isDirectory: true) }
    private static func file(_ id: String, root: URL) -> URL { folder(root).appendingPathComponent(id + ".json") }

    private static func write(_ happening: Happening, id: String, root: URL) throws {
        try FileManager.default.createDirectory(at: folder(root), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(happening), to: file(id, root: root))
    }
}
