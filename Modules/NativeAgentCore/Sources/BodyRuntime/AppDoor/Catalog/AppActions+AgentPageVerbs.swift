import Foundation
import NativeAgentCore
// Blueprint: | `AppActions+AgentPageVerbs.swift` | Owner page commands for Desk, memory, Graph, identity and helpers |

extension AppActions {
    static var agentPageVerbs: [AppAction] {
        get throws {
            [
                AppAction("desk.refresh", "desk", "Read the Desk again; every source, the page names any that stays unavailable", answers: HostWords.self,
                          tool: "upkeep", input: verb("desk_refresh"), read: true),
                AppAction("desk.remind", "desk", """
                    Turn Desk reminders on or off: scope_kind global (every project), project (scope_id: the project's name) or item \
                    (scope_id: the item's handle)
                    """, [.required("scope_kind"), .optional("scope_id"), .required("value", .boolean)], answers: HostWords.self, subject: ["scope_kind", "scope_id"],
                          tool: "upkeep", input: verb("desk_remind"), grants: true),
                AppAction("desk.veto", "desk", "Say no to a pursuit: close it as the user's no", [.required("handle", .thing(DeskEntry.self))], answers: HostWords.self, subject: ["handle"],
                          owner: .person("a veto is the user's no to the agent's own pursuit",
                                         instead: "desk.close {handle, reason} closes a pursuit of my own", name: "Vetoing one of my pursuits"),
                          irreversible: true, tool: "upkeep", input: verb("desk_veto")),
                AppAction("memories.search", "memories", "Fill the Memories page's search box, including the Work pane Screen preference I learned (three letters or more, empty shows all); memory.recall answers me directly",
                          [.required("value")], answers: HostWords.self, tool: "upkeep", input: verb("memories_search"), read: true),
                AppAction("memories.bring_back", "memories", """
                    Bring an old memory store's memories back into the agent's memory, each through the agent's own memory write with the root its recorded \
                    provenance names: from is an archive .zip, an old data folder, or its memory/memory.sqlite
                    """, [.required("from")], answers: HostWords.self, subject: ["from"],
                          owner: .person("an old store is the agent's past self; bringing it back is the user's say",
                                         name: "Bringing back my old memories"),
                          capabilities: [.memoryWrite, .toolCall], tool: "upkeep", input: verb("memories_bring_back")),
                AppAction("memories.refresh", "memories", "Read the kept memories again", answers: HostWords.self, tool: "upkeep", input: verb("memories_refresh"),
                          read: true),
                AppAction("graph.refresh", "memories", "Read the knowledge graph again", answers: HostWords.self, tool: "upkeep", input: verb("graph_refresh"), read: true),
                AppAction("graph.apply", "memories", "Remove names nothing links to from the knowledge graph; exactly those in the reviewed Graph upkeep item",
                          [.required("previewToken"), .required("expectedIDs", .strings)], answers: HostWords.self, irreversible: true, capabilities: [.memoryWrite, .toolCall],
                          tool: "upkeep", input: verb("graph_apply")),
                AppAction("personality.mind", "personality", """
                    Choose the model for memory and mind: value is an option id the Personality page's mind row offers
                    """, [.required("value")], answers: HostWords.self, owner: .person("the Memory and mind model is the user's choice of the agent's mind",
                        name: "Choosing my Memory and mind model"),
                          tool: "upkeep", input: verb("personality_mind")),
                AppAction("personality.reset", "personality", "Reset who the agent is: back up, then clear SOUL, VOICE, USER, GROWTH and AGENTS", answers: HostWords.self,
                          owner: .person("resetting identity clears who the agent is; the user does it on the Mac", asks: false, name: "Resetting who I am"),
                          irreversible: true, tool: "upkeep", input: verb("personality_reset")),
                AppAction("bots.check", "bots", "Run a helper once; its reply stays in the helper's own conversation", [.required("id", .thing(BotEntry.self))], answers: HostWords.self, subject: ["id"],
                          tool: "upkeep", input: verb("bots_check")),
                AppAction("bots.paused", "bots", "Pause or resume a helper; value true pauses its scheduled and event work", [.required("id", .thing(BotEntry.self)), .required("value", .boolean)], answers: HostWords.self,
                          subject: ["id"], tool: "upkeep", input: verb("bots_paused")),
            ]
        }
    }
}
