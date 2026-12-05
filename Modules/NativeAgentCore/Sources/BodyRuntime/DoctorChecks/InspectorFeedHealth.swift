// Blueprint: | `InspectorFeedHealth.swift` | Read persisted turn-trace observation health |

public enum InspectorFeedHealth {
    public static func check(isOpen: Bool, observationActive: Bool, pending: Bool = false) -> CheckResult {
        guard isOpen else {
            return CheckResult(source: TurnTraceWindowReader.source, id: "live.inspector_feed", title: "Inspector live feed", status: "not needed",
                detail: "Inspector is closed; its evidence remains owned by the engine.")
        }
        if !observationActive, pending {
            return CheckResult(source: TurnTraceWindowReader.source, id: "live.inspector_feed", title: "Inspector live feed", status: "unmeasured",
                detail: "Inspector is opening its live trace feed.")
        }
        return CheckResult(source: TurnTraceWindowReader.source, id: "live.inspector_feed", title: "Inspector live feed",
            status: observationActive ? "ok" : "fail",
            detail: observationActive
                ? "Inspector observes the persisted traces shared with phone summaries."
                : "Inspector cannot observe changes to its persisted traces.",
            harm: observationActive ? nil : "New saved turn events may not appear in Inspector.")
    }
}
