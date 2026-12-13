import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacControl+Volume.swift` | Mac output volume changes and readback |

extension MacControl {
    func handleVolume(_ body: [String: JSONValue]) async throws -> MacControlResult {
        let level = body["level"]?.integerValue.flatMap(Int.init(exactly:)), adjust = body["adjust"]?.integerValue.flatMap(Int.init(exactly:))
        let range = MacVolumeRequest.percentRange
        guard !(level != nil && adjust != nil),
              level.map({ range.contains($0) }) ?? true,
              adjust.map({ (-100...100).contains($0) }) ?? true else {
            throw MacControlError.missingField("level \(MacVolumeRequest.boundsText) or adjust −100–100, not both")
        }
        var commands: [String] = []
        if let level { commands.append("set volume output volume \(level)") }
        if let adjust {
            commands.append("set v to (output volume of (get volume settings)) + (\(adjust))")
            commands.append("if v < \(range.lowerBound) then set v to \(range.lowerBound)")
            commands.append("if v > \(range.upperBound) then set v to \(range.upperBound)")
            commands.append("set volume output volume v")
        }
        if case .bool(let muted)? = body["muted"] { commands.append("set volume output muted \(muted)") }
        commands.append("return ((output volume of (get volume settings)) as string) & \"|||\" & ((output muted of (get volume settings)) as string)")
        let started = now()
        let raw = try await appleScriptAdapter.runSystemVolume(script: commands.joined(separator: "\n"))
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|||")
        guard parts.count == 2, let observed = Int(parts[0]), ["true", "false"].contains(parts[1]) else {
            throw MacControlError.malformedResponse("volume readback")
        }
        return MacControlResult(ok: true, action: "volume",
            output: .object(["level": .int(Int64(observed)), "muted": .bool(parts[1] == "true"),
                             "effects": .string(commands.count == 1 ? "none" : "occurred")]),
            error: nil, durationMs: Int(now().timeIntervalSince(started) * 1000))
    }
}
