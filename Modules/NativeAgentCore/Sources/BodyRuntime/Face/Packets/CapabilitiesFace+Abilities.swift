import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `CapabilitiesFace+Abilities.swift` | In my hands first: each act a hand stands before, what the hand does, since when, how often it stood in and whether it helps, with off and remove; what has not run for a month stands together with when it last ran; then abilities under what they are for: what each does in a sentence, its state only when it is not simply on, what is broken, not watching or waiting for a yes first in its group, and its Turn on, Approve and Turn off; switched-off ones and the ones that came with the app each stand in one folded row; an opened ability carries its description, evidence, use and code |

extension CapabilitiesFace {
    nonisolated static func abilityRowID(_ tool: ToolRecord) -> String { "ability." + tool.id + "@" + (tool.reviewedKeepDigest ?? "") }

    private struct Purpose: Sendable {
        let key: String
        let title: String
        var rows: [PartFace.Row] = []
        var asks: Bool { rows.contains(where: needsLook) }
    }

    @concurrent nonisolated static func abilities(_ tools: ToolsFacade, dataRoot: URL) async throws -> [PartFace.Section] {
        let records = try await tools.listAuthored(), wakes = await Wakes.read(dataRoot)
        let shipped = records.filter { $0.validationStatus == "bundled" }, own = records.filter { $0.validationStatus != "bundled" }
        func inOrder(_ tools: [ToolRecord]) -> [ToolRecord] { tools.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) } }
        let now = Date(), idle = Dictionary(uniqueKeysWithValues: own.compactMap { tool in tool.unused(at: now).map { (tool.id, $0) } })
        let standing = try ToolDispatcher.checkedAuthoredCatalog(dataRoot: dataRoot).get().hands.values.sorted { $0.verb < $1.verb }
        let proofs: [(hand: Hand, proof: KnowHow.Proof)]? = standing.isEmpty ? [] : try? await KnowHow.hands(dataRoot: dataRoot, through: Date())
        func handRows(unused: Bool) -> [(id: String, row: PartFace.Row)] {
            standing.filter { (idle[$0.id] != nil) == unused }.compactMap { hand in
                records.first { $0.id == hand.id }.map {
                    (id: hand.id, row: handRow(hand, $0, proof: proofs.map { $0.first { $0.hand.mark == hand.mark }?.proof }, tools: tools, wakes: wakes))
                }
            }
        }
        let inHand = handRows(unused: false).map(\.row)
        let held = Set(standing.map(\.id))
        let off = own.filter(isOff)
        var purposes: [String: Purpose] = [:]
        var alone: [PartFace.Row] = []
        for (key, members) in Dictionary(grouping: own.filter { !isOff($0) && !held.contains($0.id) && idle[$0.id] == nil }, by: purpose) {
            let rows = needsFirst(inOrder(members).map { abilityRow($0, tools: tools, wakes: wakes) })
            if members.count < 3 { alone += rows } else { purposes[key] = .init(key: key, title: purposeTitle(key, members), rows: rows) }
        }
        var groups = purposes.values.sorted {
            $0.asks != $1.asks ? $0.asks : $0.rows.count != $1.rows.count ? $0.rows.count > $1.rows.count : $0.title < $1.title
        }
        if !alone.isEmpty { groups.append(.init(key: "other", title: groups.isEmpty ? "What I made" : "Other things", rows: needsFirst(alone.sorted { $0.title < $1.title }))) }
        var rows: [PartFace.Row] = [.init(id: "guidance.build", title: "Teach me something new",
            detail: "Tell me what you'd like me to learn. You can edit the message before sending.",
            actions: [.init(id: "skill.build", label: "Start in chat", doors: ["mac"], call: .init("skill.build"))])]
        if !inHand.isEmpty {
            rows.append(.init(id: "abilities.hands", title: "In my hands", detail: "I now do these my own way. " + names(inHand),
                tone: groupTone(inHand), rows: needsFirst(inHand)))
        }
        rows += groups.map { .init(id: "abilities." + $0.key, title: $0.title, detail: names($0.rows), tone: groupTone($0.rows), rows: $0.rows) }
        var unused = handRows(unused: true)
        for tool in own where idle[tool.id] != nil && !held.contains(tool.id) { unused.append((id: tool.id, row: abilityRow(tool, tools: tools, wakes: wakes))) }
        if !unused.isEmpty {
            let resting = unused.sorted { (idle[$0.id]?.since ?? now, $0.row.title) < (idle[$1.id]?.since ?? now, $1.row.title) }.map { id, shown -> PartFace.Row in
                var row = shown
                row.detail = [idle[id].map(lastRan), row.detail].compactMap { $0 }.joined(separator: " ")
                return row
            }
            rows.append(.init(id: "abilities.unused", title: "Not used for a month",
                detail: "I can put these away and bring them back. " + names(resting),
                tone: groupTone(resting) ?? .quiet, rows: resting))
        }
        if !off.isEmpty {
            let switchedOff = inOrder(off).map { abilityRow($0, tools: tools, wakes: wakes) }
            rows.append(.init(id: "abilities.off", title: "Switched off", detail: names(switchedOff), tone: .quiet, rows: switchedOff))
        }
        let came = needsFirst(inOrder(shipped.filter { !held.contains($0.id) }).map { abilityRow($0, tools: tools, wakes: wakes) })
        return [.init(id: learned, rows: rows), .init(id: builtIn, rows: came.isEmpty ? [] : [
            .init(id: "abilities.shipped", title: "Abilities I came with", detail: names(came), tone: groupTone(came), rows: came)], folded: true)]
    }

    nonisolated static func needsLook(_ row: PartFace.Row) -> Bool { row.tone == .failed || row.tone == .attention }

    nonisolated static func groupTone(_ rows: [PartFace.Row]) -> PartFace.Tone? { rows.contains(where: needsLook) ? .attention : nil }

    nonisolated static func needsFirst(_ rows: [PartFace.Row]) -> [PartFace.Row] {
        rows.filter(needsLook) + rows.filter { !needsLook($0) }
    }

    nonisolated private static func lastRan(_ idle: ToolRecord.Unused) -> String {
        let day = idle.since.formatted(.dateTime.month(.abbreviated).day())
        return idle.ran == nil ? "Added \(day). I haven't used it yet." : "Last used \(day)."
    }

    nonisolated private static func isOff(_ tool: ToolRecord) -> Bool {
        tool.status == "disabled" && tool.candidateDigest == nil && tool.validationErrors?.isEmpty != false
    }

    nonisolated private static func title(_ tool: ToolRecord) -> String {
        tool.name.contains(" ") ? tool.name
            : CapabilityRecord.sentenceCase(tool.name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " "))
    }

    nonisolated private static func abilityRow(_ tool: ToolRecord, tools: ToolsFacade, wakes: Wakes) -> PartFace.Row {
        let on = tool.status == "active", waiting = !on || tool.candidateDigest != nil, off = isOff(tool)
        let refusal: String? = !waiting ? nil : (tool.candidateDigest ?? tool.codeFingerprint) != nil && tool.keepReview == nil
            ? "I can't read this version. Reopen Capabilities to check it again." : tools.keepRefusal(tool, turn: nil)
        var actions: [PartFace.Action] = []
        if waiting, refusal == nil {
            var keep: [String: PartFace.Value] = ["id": .string(tool.id)]
            if let digest = tool.reviewedKeepDigest { keep["version"] = .string(digest) }
            actions.append(.init(id: "ability.keep", label: off ? "Turn on" : "Approve", role: .primary, doors: ["mac"], call: .init("ability.keep", keep)))
        }
        if tool.status != "disabled" {
            actions.append(.init(id: "ability.off", label: "Turn off", role: .destructive, doors: ["mac"], call: .init("ability.off", ["id": .string(tool.id)])))
        }
        let broken = tool.validationErrors?.isEmpty == false, failed = lastRunFailure(tool) != nil, unwatched = on && wakes.missing(tool.id)
        let detail = [TodayWords.firstSentence(tool.description), broken ? "It didn't pass its check." : nil,
                      on && waiting && refusal == nil ? "A new version is waiting for you." : nil,
                      refusal.map { (off ? "I can't turn it on yet. " : on ? "I can't use the new version yet. " : "") + $0 },
                      failed ? "It didn't work the last time I used it." : nil,
                      on ? wakes.sentence(tool.id, declares: tool.fields["wake"]?.arrayValue?.isEmpty == false) : nil].compactMap { $0 }.filter { !$0.isEmpty }
        let value: String? = off || !waiting ? nil : on ? "On" : refusal == nil ? "Waiting for you" : "Not ready"
        return .init(id: abilityRowID(tool), title: title(tool), detail: detail.isEmpty ? nil : detail.joined(separator: " "), value: value,
            tone: broken || failed ? .failed : unwatched ? .attention : off ? .quiet : !waiting ? nil : refusal == nil ? .attention : .quiet, open: "page:capabilities/" + abilityRowID(tool),
            actions: actions.isEmpty ? nil : actions)
    }

    nonisolated private static func handRow(_ hand: Hand, _ tool: ToolRecord, proof: KnowHow.Proof??, tools: ToolsFacade, wakes: Wakes) -> PartFace.Row {
        var row = abilityRow(tool, tools: tools, wakes: wakes)
        let act = ToolActivityPresentation.act(ToolNameAliases.actionKey(hand.verb))
        let since = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(hand.since).map { "Since " + $0.formatted(.dateTime.month(.abbreviated).day()) + "." }
        var record = "I can't check its past results right now."
        if let read = proof {
            let stood = read?.beside.count ?? 0
            record = "I haven't used it yet."
            if let read, stood > 0 {
                record = stood == 1 ? "I used it once." : "I used it \(stood) times."
                record += " \(read.beside.failed) failed."
                if read.without.count > 0 { record += " Before, \(read.without.failed) of \(read.without.count) failed." }
                record += read.helped == true ? " It helps." : read.helped == false ? " It hasn't helped." : " Too early to say if it helps."
            }
        }
        row.title = AgentScreen.clip(act, 80)
        row.detail = [row.detail ?? hand.does, since, record].compactMap { $0 }.joined(separator: " ")
        row.actions = (row.actions ?? []) + [.init(id: "ability.drop", label: "Remove…", role: .destructive, doors: ["mac"],
            call: .init("ability.drop", ["id": .string(tool.id)]),
            confirm: "Remove \(title(tool)) and its versions for good? I'll keep what I learned in memory and go back to my original way of doing this.")]
        return row
    }

    nonisolated private static func lastRunFailure(_ tool: ToolRecord) -> String? {
        guard tool.status == "active" else { return nil }
        return AbilityStore.failedRun(tool.fields, version: tool.fields["learned"]?.objectValue?["use"]?.objectValue?["version"])?.words
    }

    nonisolated private static func purpose(_ tool: ToolRecord) -> String {
        let face = tool.fields["face"]?.objectValue ?? [:]
        if face["projection"] == .bool(true), face["page"]?.stringValue.map({ PartFaces.ownPageRefusal($0) == nil }) ?? true { return "pages" }
        let verbs = (tool.fields["answers"]?.objectValue?.keys.sorted() ?? []) + [face["action"]?.stringValue].compactMap { $0 } + (tool.actions ?? [])
        let apps = (tool.permissions ?? []).compactMap { reach -> String? in
            let parts = reach.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, ["app_read", "app_write"].contains(String(parts[0])) else { return nil }
            return parts[1].split(separator: ".").last.map(String.init)
        }
        let declared = [face["page"]?.stringValue].compactMap { $0 } + verbs.map { String($0.prefix { $0 != "." }) } + apps
        let key = (declared.first { !$0.isEmpty } ?? String(tool.id.prefix { $0 != "-" })).lowercased()
        return QuietToolPage.page(named: key)?.id ?? key
    }

    nonisolated private static func purposeTitle(_ key: String, _ members: [ToolRecord]) -> String {
        if key == "pages" { return "Pages I draw" }
        if let page = QuietToolPage.page(named: key) { return page.title }
        let word = "\\b" + NSRegularExpression.escapedPattern(for: key) + "\\b"
        for tool in members {
            guard let said = tool.description.range(of: word, options: [.regularExpression, .caseInsensitive]) else { continue }
            let spelled = String(tool.description[said])
            if spelled.contains(where: \.isUppercase) { return spelled }
        }
        return key.prefix(1).uppercased() + key.dropFirst()
    }

    nonisolated static func abilityDocument(_ tool: ToolRecord, dataRoot: URL) async throws -> String {
        var notes: [String] = [title(tool)]
        func note(_ title: String, _ text: String?) {
            guard let text, !text.isEmpty else { return }
            notes.append(title + ":\n" + text)
        }
        func json(_ title: String, _ value: JSONValue) {
            do { note(title, try value.serialize(pretty: true)) }
            catch { note(title, "Could not be shown: " + error.localizedDescription) }
        }
        note("What I'm told about it", tool.description)
        var facts: [String] = tool.autoCreated == true ? ["Written by me"] : []
        switch tool.validationStatus {
        case "bundled": facts.append("Came with the app")
        case "kept": facts.append("Kept")
        case "replayed": facts.append("Checked by replaying a past run")
        case "rehearsed": facts.append("Tried out")
        case "unvalidated", nil: facts.append("No check recorded")
        case let status?: facts.append(CapabilityRecord.sentenceCase(status))
        }
        if let uses = tool.useCount { facts.append(uses == 1 ? "Used once" : "Used \(uses) times") }
        note("Status", facts.joined(separator: " · "))
        note("What went wrong last time", lastRunFailure(tool))
        note("What wakes it", await Wakes.read(dataRoot).document(tool.id))
        do {
            let usage = try await AbilityStore.wakeUsage(dataRoot: dataRoot, part: tool.id)[tool.id]
            if let usage { note("Woke by itself", usage.line) }
            else if tool.fields["wake"]?.arrayValue?.isEmpty == false { note("Woke by itself", AbilityStore.WakeUsage().line) }
        } catch { note("Woke by itself", "Could not be read: " + error.localizedDescription) }
        note("Triggers", tool.triggers.joined(separator: ", "))
        note("Permissions", tool.permissions?.joined(separator: ", "))
        note("Validation errors", tool.validationErrors?.joined(separator: " "))
        note("Saved at", (tool.activePath ?? tool.proposalPath).map(UserDisplayFormatters.tildifyPath))
        if let review = tool.keepReview, case .string(let version)? = review["version"], case .string(let code)? = review["code"],
           let reach = review["reach"] {
            note(tool.candidateDigest == nil ? "Version to turn on" : "Waiting version", version)
            if case .string(let description)? = review["description"] { note("This version", description) }
            json("Reach", reach)
            note("Code", code)
            let declarations = review.filter { !["code", "description", "reach", "version"].contains($0.key) }
            if !declarations.isEmpty { json("Declarations and fixtures", .object(declarations)) }
        }
        let evidence = tool.fields.filter { ["validation_evidence", "candidate_validation_evidence", "learned"].contains($0.key) }
        if !evidence.isEmpty { json("Evidence and learned use", .object(evidence)) }
        return notes.joined(separator: "\n\n")
    }
}
