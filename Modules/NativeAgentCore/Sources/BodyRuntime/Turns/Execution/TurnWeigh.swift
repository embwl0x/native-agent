import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
// Blueprint: | `TurnWeigh.swift` | Run the turn’s effect-free weighing and choice of a free hour |

public enum TurnWeigh {
    public enum Weighed: Sendable, Equatable {
        case worth(Double, said: JSONValue?)
        case ungrown(program: String)
        case failed(program: String, why: String)
        case unavailable(why: String)
    }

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
        let held: OwnedProgramRunner.Held
        do { held = try runner.holdTurn(file) } catch {
            return .unavailable(why: "Its helper did not start: \(error.localizedDescription)")
        }
        let input: JSONValue = .object(["weigh": .object(["happening": happening, "felt": felt])])
        let receipt = await held.step(input: input, host: Host(),
            execution: .init(turn: nil, surface: "attention", deadlines: OperationDeadlines()))
        guard case .object(let out) = receipt, out["status"] == .string("ok") else {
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
        default: return .failed(program: file.bodyDigest, why: "Return a finite number or an object with a finite numeric worth. Negative values count as zero.")
        }
    }

    static func chooseHour(_ cares: [JSONValue], free: Bool, dataRoot: URL) async throws -> UUID {
        let runner = OwnedProgramRunner(dataRoot: dataRoot)
        let input: JSONValue = .object(["chooseHour": .array(cares), "notebook": .object(try AttentionNotebook.read(dataRoot: dataRoot))])
        func ask(_ file: AbilityStore.File) async throws -> [String: JSONValue]? {
            try await runner.holdTurn(file).step(input: input, host: Host(),
                execution: .init(turn: nil, surface: "attention", deadlines: OperationDeadlines())).objectValue
        }
        var out: [String: JSONValue]?, grown = false
        if free, let current = try AbilityStore(dataRoot: dataRoot).read(id: TurnProgram.id) {
            out = try await ask(current)
            grown = out?["returned"]?.objectValue?["grown"] != .bool(false)
        }
        if !grown { out = try await ask(seed()) }
        guard out?["status"] == .string("ok"), let raw = out?["returned"]?.objectValue?["care"]?.stringValue,
              let id = UUID(uuidString: raw) else {
            let why = out?["error"]?.objectValue?["message"]?.stringValue ?? out?["detail"]?.stringValue
            throw PersistenceCoreError.ioFailure(why ?? "chooseHour did not return a care ID.")
        }
        return id
    }

    public static func seed() throws -> AbilityStore.File {
        try AbilityStore.decode(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/abilities/turn.js"))
    }

    public static func seedWeigh(dataRoot: URL) async throws -> String? {
        try await AbilityStore.seedFunction("weigh", of: TurnProgram.id, dataRoot: dataRoot)
    }

    final class Host: NoEffectsTurnHost {
        func reach(_ name: String, execution: OwnedProgramExecution) async throws -> JSONValue {
            throw SenseFailure(code: "unknown_reach", message: "chooseHour, weigh and hear receive everything they read. turn.\(name)() belongs to step.")
        }
        func doorInput(id: String, given: [JSONValue]) -> Result<[String: JSONValue], OwnedProgramRunner.ScriptError> {
            .failure(.init(reason: "effects_only", detail: "chooseHour, weigh and hear can only return a judgment."))
        }
    }
}
