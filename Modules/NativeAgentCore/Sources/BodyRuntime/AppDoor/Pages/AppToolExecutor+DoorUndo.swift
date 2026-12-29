import SenseCore
import MacNerves
import MindCore
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `AppToolExecutor+DoorUndo.swift` | Resolve an undo by its step, admit the owner's inverse and settle its original row from readback |

extension AppToolExecutor {
    private static func alreadyBack(_ words: String = "Already back") -> JSONValue {
        .object(["status": .string("no_change"), "changed": .bool(false), "effects": .string("none"), "detail": .string(words)])
    }

    private static func staleUndo() -> JSONValue {
        failure("stale_undo", "I can't verify that step. Nothing was written.")
    }

    @MainActor
    func doorUndo(input: [String: JSONValue], turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let session = turn.verifiedSessionID ?? input["__session_id"]?.scalarText ?? ""
        let receipt = input["receipt"]?.trimmedString
        let another = receipt?.hasSuffix(UndoStep.otherName) == true
        let named = receipt.map { another ? String($0.dropLast(UndoStep.otherName.count)) : $0 }
        guard input["receipt"] == nil || named?.isEmpty == false else { return Self.staleUndo() }
        let steps = try await UndoEndings.steps(named: named, session: session, root: root, turn: turn)
        var stands = false
        for held in steps {
            let step = held.step
            if let ending = held.ending, ending.outcome != .unknown { return Self.alreadyBack("That step was already settled. " + ending.said) }
            let args: [String: JSONValue]
            switch await UndoState.read(step, root: root, host: quietHost()) {
            case .ready(let given):
                guard !another else { return Self.staleUndo() }
                args = given
            case .another(let name, let given):
                guard another else {
                    return Self.doorRefusal("destination_exists", "That name is taken. I can put it back as \(name).",
                        remedy: "correct_arguments", "Use this receipt to accept that name.",
                        next: ["action": .string("undo"), "args": .object(["receipt": .string(step.id + UndoStep.otherName)])])
                }
                args = given
            case .back(let destination):
                guard named != nil else { stands = true; continue }
                let ending = UndoEnding(undo: turn.act ?? turn.run, by: turn.personAct == nil ? "agent" : "person",
                    at: NativeTimestampFormat.plainZulu(Date()), outcome: .alreadyBack, destination: destination)
                if input["preview"] != .bool(true), turn.doorPreview == nil, UndoEndings.claim(step, root: root) {
                    defer { UndoEndings.release(step, root: root) }
                    try await UndoEndings.set(ending, of: step, session: held.session, dataRoot: root, turn: turn, publishes: true)
                }
                return Self.alreadyBack()
            case .unavailable(let words): return Self.failure("undo_unavailable", words)
            }
            guard let perform = execution.perform else { return Self.failure("door_unavailable", "I need a chat turn to take that back.") }
            var call: [String: JSONValue] = ["action": .string(step.trashed ? "files.move" : step.action), "args": .object(args),
                "__session_id": .string(session), "__undo_receipt": .string(step.id)]
            if input["preview"] == .bool(true) { call["preview"] = .bool(true) }
            return try await perform("app", call, turn, execution)
        }
        return stands ? Self.alreadyBack() : Self.failure("undo_unavailable", "I don't have a change I can take back here.")
    }

    @MainActor
    func doorUndoReplay(_ saved: JSONValue, input: [String: JSONValue], surface: String, inProcess: Bool, turn: Turn,
                        execution: AppActionExecution) async throws -> JSONValue {
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        return try await Self.replayUndo(saved, input: input, turn: turn, root: root, host: quietHost()) { serving, proof in
            var replay = execution
            replay.undoReceipt = proof
            return try await self.runAppDoor(input: input, surface: surface, inProcess: inProcess, turn: serving, execution: replay)
        }
    }

    @MainActor
    static func replayUndo(_ saved: JSONValue, input: [String: JSONValue], turn: Turn, root: URL, host: (any QuietToolHost)?,
                           perform: @MainActor @Sendable (Turn, JSONValue) async throws -> JSONValue) async throws -> JSONValue {
        let session = turn.verifiedSessionID ?? input["__session_id"]?.scalarText ?? ""
        guard let named = saved.nonblankString,
              let held = try await UndoEndings.steps(named: named, session: session, root: root, turn: turn).first,
              input["action"] == .string(held.step.trashed ? "files.move" : held.step.action) else { return Self.staleUndo() }
        let step = held.step
        guard UndoEndings.claim(step, root: root) else { return Self.failure("undo_busy", "I'm already taking that step back.") }
        defer { UndoEndings.release(step, root: root) }
        if let ending = held.ending, ending.outcome != .unknown { return Self.alreadyBack("That step was already settled. " + ending.said) }
        let args: [String: JSONValue]
        switch await UndoState.read(step, root: root, host: host) {
        case .ready(let given), .another(_, let given): args = given
        case .back: return Self.alreadyBack()
        case .unavailable(let words): return Self.failure("undo_unavailable", words)
        }
        guard input["args"] == .object(args) else { return Self.staleUndo() }
        var serving = turn
        let destination = args["destination"]?.stringValue
        if step.trashed, let destination { serving[TrashReturn.self] = TrashReturn(step, destination: destination) }
        var proof: [String: JSONValue] = ["before": .string(step.before), "version": .string(step.after)]
        if step.action == "agent.recipe_write" { proof["host"] = .string(step.subject) }
        if step.action == "setting.set" {
            let saved = try step.settingEvidence().policy
            proof["chat_access_after"] = saved?["chat_access_after"]
            proof["saved_before"] = saved?["saved_before"]
            proof["saved_after"] = saved?["saved_after"]
            proof["setting"] = .string(step.subject)
            proof["old_value"] = args["value"]
            proof["new_value"] = try JSONValue.parse(Data(step.after.utf8))
        }
        if input["preview"] == .bool(true) || turn.doorPreview != nil {
            return try await perform(serving, .object(proof))
        }
        let undo = turn.act ?? turn.run, by = turn.personAct == nil ? "agent" : "person"
        let ended: @Sendable (UndoEnding.Outcome) -> UndoEnding = { outcome in
            UndoEnding(undo: undo, by: by, at: NativeTimestampFormat.plainZulu(Date()), outcome: outcome, destination: destination)
        }
        let before: UndoEnding?
        do {
            before = try await UndoEndings.set(ended(.unknown), of: step, session: held.session, dataRoot: root, turn: turn, publishes: false)
        } catch {
            if error is CancellationError { throw error }
            return Self.failure("undo_unrecorded", "I couldn't save that step, so I left it alone. " + error.localizedDescription)
        }
        let settled: @Sendable (UndoEnding?) async -> String? = { ending in
            await NativeAgentCore.settle {
                do {
                    try await UndoEndings.set(ending, of: step, session: held.session, dataRoot: root, turn: turn, publishes: true)
                    return nil
                } catch {
                    let words = "I couldn't save the outcome on that step. " + error.localizedDescription
                    nativeLog("[undo] %@", words)
                    return words
                }
            }
        }
        do {
            let result = try await perform(serving, .object(proof))
            let waits = ChatToolOutcome.isWaitingOnPerson(result)
            let untouched = waits || ToolResult(result).effects == .some(ToolFailureError.Effects.none)
            let changed = result.objectValue?["changed"] == .bool(true)
            var answer = result
            let ending: UndoEnding?
            if !waits, ChatToolOutcome.outputLooksSuccessful(result) {
                if case .back(let at) = await UndoState.read(step, root: root, host: host), at == destination {
                    ending = ended(changed ? .takenBack : .alreadyBack)
                    if !changed { answer = Self.alreadyBack() }
                } else {
                    ending = ended(.unknown)
                    answer = .object(["status": .string("outcome_unknown"), "effects": .string("unknown"),
                        "detail": .string("I couldn't confirm the previous state after that undo.")])
                }
            } else { ending = untouched ? before : ended(.unknown) }
            guard let issue = await settled(ending), case .object(var fields) = answer else { return answer }
            fields["undo_ending"] = .string(issue)
            return .object(fields)
        } catch {
            _ = await settled((error as? ToolFailureError)?.effects == .some(ToolFailureError.Effects.none) ? before : ended(.unknown))
            throw error
        }
    }
}
