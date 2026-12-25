import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `Faults+Mind.swift` | What the mind says is wrong with it now: its organs' last beats, a thought that could not open, the night's cursor, turns not yet remembered and the saved profile |

extension Faults {
    static func mind(_ root: URL) async throws -> [Fault] {
        var faults = try await organs(root)
        if let thought = try await Attention.thoughts(dataRoot: root).max(by: { $0.at < $1.at }), let why = MindStream.whyUnopened(thought) {
            faults.append(Fault(id: "mind.thought", title: "Thinking", words: "The last thought could not begin: " + why,
                since: NativeTimestampFormat.parseISO8601(thought.at),
                remedy: Repair.remedy(owner: "The agent's thoughts", nextCall: call("mind.think_now"), tap: nil), steeredBy: thought.steeredBy))
        }
        do { _ = try await EngineSleep.parseNightCursor(dataRoot: root, now: Date()) } catch let failure as EngineSleep.NightCursorFailure {
            faults.append(Fault(id: "mind.night", title: "The night", words: "The night can't read where the last one ended: " + failure.cause, since: nil,
                remedy: Repair.remedy(owner: failure.source, nextCall: call("mind.night"), tap: nil), steeredBy: []))
        }
        if let held = await AdaptiveMemoryPromoter.shared.heldMoments(dataRoot: root) {
            faults.append(Fault(id: "memory.moments", title: "Remembering", words: (held.count == 1 ? "A turn is" : "\(held.count) turns are")
                + " not remembered yet: " + held.why, since: held.since,
                remedy: Repair.remedy(owner: "cognition/cognition.sqlite", nextCall: call("doctor.run"), tap: nil,
                    instruction: "Read what Doctor says of the named cause; each turn is remembered on its own once that is well."),
                steeredBy: held.steeredBy))
        }
        if NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: root) {
            do { _ = try PersonaCompiler.compileProfile(dataRoot: root) } catch {
                let file = root.appendingPathComponent("memory/profile.json")
                faults.append(Fault(id: "persona.profile", title: "The saved profile", words: error.localizedDescription,
                    since: (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
                    remedy: Repair.remedy(owner: "memory/profile.json", nextCall: call(PersonaCompiler.profileRepairAction), tap: nil), steeredBy: []))
            }
        }
        return faults
    }

    private static func organs(_ root: URL) async throws -> [Fault] {
        guard root.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL, let body = try await OrganBody.read() else { return [] }
        let loops = await BackgroundLoopLifetimes.shared.configuredLoops()
        func fault(_ organ: String, _ words: String, since: Date?) -> Fault? {
            guard loops[organ] == nil, organ != AppLife.organ, !organ.hasPrefix("agent:") else { return nil }
            let name = OrganBody.name(organ)
            return Fault(id: "organ:" + organ, title: name.prefix(1).uppercased() + name.dropFirst(), words: words, since: since,
                remedy: Repair.remedy(owner: "My body: " + name, nextCall: call(levers[organ] ?? "mind.body"), tap: nil), steeredBy: [])
        }
        return body.lines.compactMap { line in
            guard let deviation = line.deviation, deviation.kind == .failed || deviation.kind == .stuck else { return nil }
            return fault(line.organ, "It " + deviation.why, since: deviation.since)
        } + body.unreadable.compactMap { fault($0.key, "Its record does not read: " + $0.value, since: nil) }
    }

    private static let levers: [String: String] = [
        DreamBackgroundWork.dreamOrgan: "mind.dream", "rem": "mind.rem", MindClockVerb.canon.organ: "mind.canon",
        MindClockVerb.horizon.organ: "mind.horizon", MindClockVerb.rhythm.organ: "mind.rhythm",
        MindClockVerb.maintenance.organ: "mind.maintenance", MindClockVerb.residualRepair.organ: "mind.residual_repair",
    ]

    private static func call(_ action: String) -> JSONValue {
        .object(["tool": .string("app"), "input": .object(["action": .string(action)])])
    }
}
