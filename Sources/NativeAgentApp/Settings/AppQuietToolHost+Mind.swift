import BodyRuntime
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `AppQuietToolHost+Mind.swift` | `AppQuietToolHost`: Separate real and inert dream calls; part management |

extension AppQuietToolHost {

    func runMind(verb: String, input: [String: JSONValue], turn: Turn) async throws -> QuietMindOutcome {
        if verb == "rem", input["repair"] == .bool(true) {
            do {
                _ = try await NativeAgentEngine.runRem(dataRoot: appModel.engine.dataRoot, repair: true)
            } catch { return (false, error.localizedDescription, [:]) }
            return try HostWords("REM staging checked under Trust and archival completed without generating new proposals.").outcome()
        }
        if verb == "misses" { return await AppToolExecutor.quietMindMisses(dataRoot: appModel.engine.dataRoot, turn: turn) }
        if verb == "sleep" {
            switch await NativeAgentEngine.sleep(dataRoot: appModel.engine.dataRoot) {
            case .started(let began):
                return try SleepAnswer("The night started. It runs the available dream and REM work, then reads your parts; "
                    + "a thought follows if that reading or a dream asks for one. It is your own night, whoever asked for it. "
                    + "mind.night shows the reading once it settles.",
                    began: NativeTimestampFormat.plainZulu(began)).outcome()
            case .stopped(let began):
                return (false, "The night was admitted and stopped before its dream and part reading ran.",
                    ["status": .string("stopped"), "began": .string(NativeTimestampFormat.plainZulu(began)),
                     "effects": .string("occurred")])
            case .alreadyRunning(let began):
                return (false, "The night that began at \(NativeTimestampFormat.plainZulu(began)) is already running; "
                    + "mind.night shows its reading once it settles.",
                    ["status": .string("already_running"), "began": .string(NativeTimestampFormat.plainZulu(began)),
                     "execution": .string("not_run"), "effects": .string("none")])
            case .failed(let cause):
                return (false, "The night did not start: " + cause,
                    ["status": .string("failed"), "cause": .string(cause),
                     "execution": .string("not_run"), "effects": .string("none")])
            }
        }
        if verb == "night" {
            let through = Date()
            let since: Date
            if let given = input["since"] {
                guard case .string(let text) = given, let date = NativeTimestampFormat.parseISO8601(text) else {
                    return (false, "since must be an ISO-8601 time; nothing was read.", ["argument_path": .string("since")])
                }
                since = date
            } else { since = through.addingTimeInterval(-86_400) }
            do {
                return try await EngineSleep.read(dataRoot: appModel.engine.dataRoot, since: since, through: through).outcome()
            } catch { return (false, error.localizedDescription, ["argument_path": .string("since")]) }
        }
        guard let runtime = NativeAgentEngine.liveCognition else { return (false, "There is no running mind: it starts when setup finishes.", [:]) }
        return try await AppToolExecutor.runQuietMind(
            verb: verb, input: input, runtime: runtime,
            dataRoot: appModel.engine.dataRoot, remPolicy: trustPolicy, turn: turn,
            dreamEnabled: { try await dreamEnabled() },
            runDream: {
                let run = await appModel.runDreamPassForDreams()
                return (run.ok, appModel.statusForAgent, appModel.dreamError, run.busy, run.stopped)
            }, previewDream: {
                do {
                    let result = try await NativeAgentEngine.previewDream(dataRoot: appModel.engine.dataRoot)
                    return (result.ok, result.why, result.json)
                } catch {
                    let result = NativeCognitionRuntime.recordClockRun("dream", .init("unavailable", error.localizedDescription,
                        fields: ["preview": .bool(true), "effects": .string("none"), "execution": .string("preview")]))
                    return (false, result.why, result.json)
                }
            }, runREM: {
                let feedback = await appModel.runRemPass()
                return (feedback.isSuccess, feedback.message)
            })
    }


    func managePart(verb: String, input: [String: JSONValue], steer: [String], turn: Turn,
                    invocation: Parts.Invocation) async -> QuietMindOutcome {
        let outcome = await CapabilityLifecycleCommands(dataRootOverride: appModel.engine.dataRoot)
            .managePart(verb: verb, input: input, steer: steer, turn: turn, invocation: invocation)
        if outcome.refreshTools { await appModel.engine.pages.changed(page: "capabilities") }
        if let status = outcome.toolStatus {
            let message = status.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty { appModel.statusText = message }
            appModel.statusCause = nil
        }
        return (outcome.ok, outcome.detail, outcome.fields)
    }

}
