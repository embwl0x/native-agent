import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `AgentScreen+DeskRooms.swift` | Render Desk items and notes and bind their actions |

extension AgentScreen {
    private static func deskRow(_ item: DeskItem, now: Date) -> String {
        pad("desk." + item.alias, 11) + clip(item.plainTitle, 50) + " · " + deskState(item)
            + (NativeTimestampFormat.parseISO8601FractionalFirst(item.updatedAt).map { " " + age(now.timeIntervalSince($0)) } ?? "")
    }

    package static func deskState(_ item: DeskItem) -> String {
        let missingStep = item.project == MyQueue.project && item.step == nil ? " · its step is missing; finish or cancel it" : ""
        if !item.status.isTerminal, item.waitingOn?.isEmpty == false { return item.statusDescription + missingStep }
        return item.spokenStatus + missingStep
    }

    static func deskItemRoom(workspace: WorkspaceOperation, _ value: JSONValue, projection: WorkspacePage, dataRoot: URL, scope: String,
        now: Date) async -> String? {
        guard case .object(let owner) = value, case .object(let item)? = owner["record"], let alias = item["alias"]?.stringValue,
              let handle = item["handle"]?.stringValue, case .bool(let isOpen)? = item["is_open"],
              case .array(let replies)? = item["reply_deliveries"] else { return nil }
        let name = "desk." + alias, children = JSONValue.objectArray(owner["items"])
        var header = [name] + (item["display_status"]?.stringValue ?? "").components(separatedBy: " · "), gaps: [String] = []
        if !isOpen {
            do {
                let owed = try await ExperienceStore.at(dataRoot).projection().filter {
                    (RepairOwed.isOwed($0) || $0.owes.contains { $0.key != "repair" && !$0.value.phase.isSettled })
                        && (RepairDebt($0).owner == handle || $0.evidence.contains { $0.source == "desk" && $0.id == handle }
                            || replies.contains(.string($0.id)))
                }
                if let first = owed.first {
                    let repair = RepairOwed.isOwed(first) ? first.owes["repair"] : nil
                    let face = repair.map { _ in RepairDebt(first).readout(first).words } ?? first.face?.words
                    let words = if face == first.id, let repair {
                        "repair to " + repair.to
                    } else {
                        ([face].compactMap { $0 } + first.owes.filter { !$0.value.phase.isSettled }
                            .map { $0.key + " to " + $0.value.to }.sorted()).joined(separator: " · ")
                    }
                    header.append("still owed: " + clip(words, 32) + (owed.count > 1 ? " +\(owed.count - 1) more" : ""))
                }
            } catch {
                let file = dataRoot.appendingPathComponent("experiences/experiences.sqlite")
                gaps = [readFailure(error, reason: "obligations_unavailable", remedy: Repair.remedy(owner: file.path,
                    nextCall: nil, tap: nil, instruction: ToolFailureError.fileRepairInstruction(file,
                        shape: "The obligation ledger could not be read: \(error.localizedDescription). Preserve its records and SQLite journals.")))]
            }
        }
        var notes = JSONValue.objectArray(owner["notes"]).prefix(3).reversed().map { line(NativeTimestampFormat.parseISO8601FractionalFirst($0["timestamp"]?.stringValue ?? ""), "", $0["text"]?.stringValue ?? "", now: now,
            talk: false) }
        if case .int(let count)? = owner["note_count"], count > 3 { notes.insert("+\(count - 3) earlier notes · \(name).more", at: 0) }
        var parts = children.prefix(6).map { pad("desk." + ($0["alias"]?.stringValue ?? ""), 11) + clip($0["title"]?.stringValue ?? "", 50) + " · " + (
            $0["display_status"]?.stringValue ?? "") }
        if case .int(let total)? = owner["total"], total > 6 { parts.append("+\(total - 6) more parts") }
        var names: [String: AgentWorkspaceAction] = [:], taken: Set<String> = ["note", "done", "status", "more"]
        let verbs = AgentWorkspaceReadiness.filter(workspace: workspace, projection).actions.map { button -> (String, String) in
            let verb = name + "." + word(button.label, room: "desk", taken: &taken)
            names[verb] = button.action; return (verb, button.label)
        }
        if !workspace.previewing { AgentNamed.shared.keep(dataRoot, names, room: name, scope: scope) }
        return screen(header,
            [section("ITEM", [item["title"], item["summary"], item["blocked_reason"]].compactMap { $0?.stringValue }.map { clip($0, 160) }),
             section("INTENTION", intentionLines(item["intention"])), section("NOTES",
                notes), section("PARTS", parts), section("GAPS", gaps)],
            verbs: [(name + ".note", "add a note (text)"), (name + ".done", "mark it done"), (name + ".status", "set its status (text)")] + verbs,
                back: "Back: home · desk.")
    }

    static func deskRoom(workspace: WorkspaceOperation, dataRoot: URL, person: String, now: Date) async -> String? {
        let world = await readWorld(workspace: workspace, dataRoot, now: now)
        guard let state = world.desk else {
            return freshness(world) + "\n" + screen(["DESK", "unavailable"], [[world.deskFailure ?? failureFace(.object([
                "status": .string("pending"), "reason": .string("desk_read_pending"),
                "detail": .string("The retained Desk read is not available yet; counts are unknown."),
                "remedy": Repair.terminal(instruction: "Wait for the owner read to complete; no repair cause has been observed.")]))]], verbs: [])
        }
        let split = world.split
        func rows(_ items: [DeskItem], _ cap: Int) -> [String] {
            items.prefix(cap).map { deskRow($0, now: now) }
                + (items.count > cap ? ["+\(items.count - cap) more · app {page:\"home\", find:\"<words>\"} finds one"] : [])
        }
        let parked = split.parked.isEmpty ? []
            : ["\(split.parked.count) · untouched \(split.quietDays ?? DeskParking.quietDays)d+ · app {page:\"home\", find:\"<words>\"} finds one"]
        let owed = await owedRows(dataRoot, person: person, now: now)
        let plan = DeskSequencing.compute(state, now: now)
        let intentions = MyQueue.entries(state).filter { $0.item.project == MyQueue.project }.flatMap {
            intentionLines(MyQueue.readout($0, in: state, plan: plan.byHandle[$0.item.handle]))
        }
        return freshness(world) + "\n" + screen(["DESK", "\(split.active.count) active", "\(split.parked.count) parked"] + state.boardCountSummary.components(
            separatedBy: "; ")
                + (split.waiting.isEmpty ? [] : ["\(split.waiting.count) wait on \(person)"]),
            [section("OWED", owed.agent), section("WAITING", owed.person + rows(split.waiting, 5)), section("ACTIVE", rows(split.active, 10)), section("PARKED",
                parked),
             section("MY QUEUE", intentions),
             section("ACTIONS", ["desk.wait {handle, on:\"<person>\", note?} · on:\"owner\" waits on the user"])],
            verbs: [("desk.N", "open an item"), ("desk.N.note", "add a note (text)"), ("desk.N.done", "mark one done"), (#"app {action:"desk.add", args:{title}}"#, "add work")])
    }

    private static func intentionLines(_ value: JSONValue?) -> [String] {
        guard let value else { return [] }
        guard case .object(let row) = value, let name = row["name"]?.stringValue,
              let words = row["words"]?.stringValue, let filed = row["filed_at"]?.stringValue,
              let condition = row["when"]?.stringValue, case .array(let waits)? = row["waits_on"] else {
            return ["Intention details unavailable; read desk.read for the current record."]
        }
        return [name + " · " + words, "  filed " + filed + " · condition " + condition]
            + waits.compactMap { $0.stringValue.map { "  waits on " + $0 } }
    }
}
