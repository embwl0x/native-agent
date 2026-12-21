import SenseCore
import MindCore
import Foundation
import NativeAgentCore

// Blueprint: | `OrganJudge.swift` | `OrganJudge` beat law for the mind's judges; organ names of the clock owners; loop-shaped passes as beats |

public enum OrganJudge {
    static let noteLimit = 200

    public static func beat(_ organ: String, _ outcome: OrganPulse.Outcome, note: String, yield: Int? = nil,
                            cadence: TimeInterval? = nil, progress: OrganPulse.Progress? = nil) {
        OrganPulse.record(organ, outcome, note: String(note.prefix(noteLimit)), yield: yield, cadence: cadence, progress: progress)
    }

    public static func beatOff(_ organ: String, because reason: String) {
        OrganPulse.recordOff(organ, because: String(reason.prefix(noteLimit)))
    }

    public static func beat(_ organ: String, tick: LoopTickOutcome, yield: Int? = nil, cadence: TimeInterval?) {
        switch tick {
        case .completed(let result):
            beat(organ, .worked, note: result ?? "completed", yield: yield, cadence: cadence)
        case .skipped(let reason, _, let kind):
            if tick.isHealthNeutralSkip { return }
            switch kind {
            case .off: beatOff(organ, because: reason)
            case .notNeeded: beat(organ, .nothing, note: reason, yield: yield, cadence: cadence)
            case .busy: beat(organ, .busy, note: reason, cadence: cadence)
            case .unavailable: beat(organ, .failed, note: reason, cadence: cadence)
            case .held: beat(organ, .held, note: reason, cadence: cadence)
            case .coalesced, .notDue: break
            }
        case .failed(let error):
            beat(organ, .failed, note: error, cadence: cadence)
        }
    }
}

extension MindClockVerb {
    public var organ: String {
        switch self {
        case .canon: "studio_canon"
        case .horizon: "horizon_expectations"
        case .rhythm: "person_rhythm"
        case .maintenance: "cognition_maintenance"
        case .residualRepair: "residual_repair"
        }
    }
}

extension NativeCognitionRuntime {
    public static let substrateClockCadence: TimeInterval = 24 * 60 * 60

    func beat(_ verb: MindClockVerb, _ result: MindClockResult) {
        guard !result.waits, let outcome = result.pulseOutcome else { return }
        OrganJudge.beat(verb.organ, outcome, note: result.why, yield: result.yield, progress: result.progress)
    }

    func clockOffReason(explicit: Bool) -> String? {
        let configuration = Self.loadConfiguration(defaults: preferenceDefaults, environment: configurationEnvironment)
        if !configuration.enabled { return "inner life is off" }
        if !explicit && !configuration.backgroundMicrocyclesEnabled { return "background thinking is off" }
        return nil
    }
}
