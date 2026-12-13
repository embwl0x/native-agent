import Foundation
// Blueprint: | `AgentScreen+Jobs.swift` | Read and render owner job progress |

extension AgentScreen {
    package struct JobGlance: Sendable {
        package let id: String
        package let agent: String
        package let name: String
        package let own: Bool
        package let state: String
        package let working: Bool
        package let brief: String
        package let desk: String?
        package let at: Date
        package let helper: String?
        package init(id: String, agent: String, name: String, own: Bool, state: String, working: Bool, brief: String, desk: String?, at: Date,
                     helper: String? = nil) {
            self.id = id; self.agent = agent; self.name = name; self.own = own; self.state = state; self.working = working; self.brief = brief
            self.desk = desk; self.at = at; self.helper = helper
        }
    }

    static func jobRows(store: AgentJobStore, now: Date, _ keep: (JobGlance) -> Bool, empty: String) -> [String] {
        do {
            let rows = try store.glances().filter(keep).prefix(10)
            return rows.isEmpty ? [empty] : rows.map { job in
                pad(job.helper.map { clip($0, 8) } ?? (job.own ? "line" : clip(job.name, 8)), 10) + clip(firstLine(job.brief), 44) + " · " + job.state + " · "
                    + age(now.timeIntervalSince(job.at)) + " · agent.read {agent:\"\(job.agent)\", job:\"\(job.id)\"}"
            }
        } catch { return ["your jobs could not be read: " + error.localizedDescription] }
    }

    static func crewsRoom(store: AgentJobStore, now: Date = Date()) -> String {
        screen(["CREWS", "your own lines"], [jobRows(store: store, now: now, { $0.own }, empty: "no lines yet")],
            verbs: [("agent.job {agent:\"self\", brief, instructions? or as?, model?, from?, result?}", "start a line of your own"), ("agent.jobs {agent:\"self\"}", "list them")])
    }
}
