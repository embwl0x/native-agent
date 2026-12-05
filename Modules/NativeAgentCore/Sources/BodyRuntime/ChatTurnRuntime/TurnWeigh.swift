import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
// Blueprint: | `TurnWeigh.swift` | Invoke checked CPU weighing and read its shipped seed |

public enum TurnWeigh {
    public enum Weighed: Sendable, Equatable {
        case worth(Double, said: JSONValue?)
        case ungrown(program: String)
        /// Its `weigh` threw or returned no worth: what it would weigh waits, and the repair is the agent's.
        case failed(program: String, why: String)
        /// The stem could not run it (the program unreadable, its helper did not start or answer): what it would weigh waits; the repair is the stem's.
        case unavailable(why: String)
    }

    /// Run the installed program's `weigh` once. Only an absent slot runs the seed; an unreadable slot is a failure, never permission to run another.
    public static func weigh(_ happening: JSONValue, felt: JSONValue, dataRoot: URL) async -> Weighed {
        let file: AbilityStore.File
        do { file = try AbilityStore(dataRoot: dataRoot).read(id: TurnProgram.id, slot: .current) ?? seed() }
        catch {
            return .unavailable(why: "The turn program could not be read: \(error.localizedDescription)")
        }
        return await run(file, happening: happening, felt: felt, dataRoot: dataRoot)
    }

    private static func run(_ file: AbilityStore.File, happening: JSONValue, felt: JSONValue, dataRoot: URL) async -> Weighed {
        guard file.kind == .turn else { return .failed(program: file.bodyDigest, why: "The turn slot does not hold a turn part.") }
        let runner = OwnedProgramRunner(dataRoot: dataRoot)
        let program = OwnedProgram(kind: .turn, id: file.id, version: file.bodyDigest, source: file.body, entry: .run, resident: true)
        let held: OwnedProgramRunner.Held
        do { held = try runner.holdTurn(program) } catch {
            return .unavailable(why: "Its helper did not start: \(error.localizedDescription)")
        }
        let input: JSONValue = .object(["weigh": .object(["happening": happening, "felt": felt])])
        let receipt = await runner.run(program, input: input, host: Host(),
            execution: .init(turn: nil, surface: "attention", deadlines: OperationDeadlines(), input: input), on: held)
        guard case .object(let out) = receipt, out["status"] == .string("ok") else {
            // Only an exception the program's own code raised is the agent's to repair; anything else is the stem's.
            if case .object(let fields) = receipt, case .object(let error)? = fields["error"], error["origin"] == .string("javascript") {
                return .failed(program: file.bodyDigest, why: error["message"]?.stringValue ?? "Its weigh threw.")
            }
            var why = "Its weigh returned no terminal receipt."
            if case .object(let fields) = receipt {
                if case .object(let error)? = fields["error"], case .string(let message)? = error["message"] { why = message }
                else if case .string(let detail)? = fields["detail"] { why = detail }
            }
            return .unavailable(why: why)
        }
        guard case .object(let returned)? = out["returned"] else {
            return .failed(program: file.bodyDigest, why: "Its weigh entry returned nothing.")
        }
        if returned["grown"] == .bool(false) { return .ungrown(program: file.bodyDigest) }
        switch returned["worth"] {
        case .double(let worth)?:
            return worth.isFinite ? .worth(max(0, worth), said: nil) : .failed(program: file.bodyDigest, why: "Its weigh returned \(worth).")
        case .int(let worth)?: return .worth(Double(max(0, worth)), said: nil)
        case .object(let said)?:
            switch said["worth"] {
            case .double(let worth)? where worth.isFinite: return .worth(max(0, worth), said: .object(said))
            case .int(let worth)?: return .worth(Double(max(0, worth)), said: .object(said))
            default: return .failed(program: file.bodyDigest, why: "Its weigh returned an object with no finite worth.")
            }
        default: return .failed(program: file.bodyDigest, why: "Its weigh returned no number: a worth is 0…1 per thought.")
        }
    }

    public static func seed() throws -> AbilityStore.File {
        try AbilityStore.decode(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/abilities/turn.js"))
    }

    public static func seedWeigh(dataRoot: URL) async throws -> String? {
        try await AbilityStore.seedFunction("weigh", of: TurnProgram.id, dataRoot: dataRoot)
    }

    /// CPU judgment has no reach or effects; its supplied input is all it can read.
    final class Host: NoEffectsTurnHost {
        func reach(_ name: String, execution: OwnedProgramExecution) async throws -> JSONValue {
            throw SenseFailure(code: "unknown_reach", message: "weigh and hear receive everything they read; turn.\(name)() belongs to step.")
        }
        func doorInput(id: String, given: [JSONValue]) -> Result<[String: JSONValue], OwnedProgramRunner.ScriptError> {
            .failure(.init(reason: "effects_only", detail: "weigh and hear act on nothing; they return judgment."))
        }
    }
}
