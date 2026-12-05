import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `CapabilitiesFace+Inventory.swift` | Read senses, grown abilities, chat tools and guidance |

extension CapabilitiesFace {
    /// A sense's row carries the version the user saw, so a switch acts on that version or is refused as changed.
    nonisolated static func senseRowID(_ record: SenseRecord) -> String { "sense." + record.id + "@" + String(record.version) }
    /// An ability's row carries the exact version its fold shows, so Approve keeps only what the user read.
    nonisolated static func abilityRowID(_ tool: ToolRecord) -> String { "ability." + tool.id + "@" + (tool.reviewedKeepDigest ?? "") }

    @concurrent nonisolated static func senses() async -> [PartFace.Section] {
        let footer = "Live watches and recent sense changes are on Home, under My senses."
        guard SensesHub.shared.registry != nil else {
            return [.init(id: "senses", title: "Senses", footer: footer, rows: [.init(id: "senses-unattached", title: "Senses are not connected yet",
                detail: "The sense registry is not attached to this app. Doctor's Senses installation reading (launch.senses) names why.",
                tone: .attention)])]
        }
        let records: [SenseRecord]
        do { records = try await SensesHub.shared.presentationRecords().0 }
        catch { return [issue("senses", "Senses", "Senses registry unavailable: " + error.localizedDescription)] }
        let rows = (records.filter { $0.status != .on } + records.filter { $0.status == .on }).map { record -> PartFace.Row in
            let state = switch record.status {
            case .unavailable: "Unavailable"
            case .draft: "Not ready yet"
            case .on: "On"
            case .off: record.disabledBy == "owner" ? "Off, switched off by you" : "Off"
            }
            let origin = switch record.origin {
            case .builtIn: "Built in"
            case .grown: "Grown"
            case .shared: "Shared"
            }
            let cost: String
            if record.origin == .builtIn && record.version == 1 {
                cost = "Growth cost: $0"
            } else if let usd = record.growthCostUSD, usd.isFinite, usd >= 0 {
                cost = "Growth cost: " + usd.formatted(.currency(code: "USD"))
            } else {
                cost = "Growth cost: not recorded"
            }
            var lines = ["\(origin) · \(record.uses) uses · \(record.corrections) corrections"]
            if let reason = record.unavailableReason { lines.append(reason) }
            lines.append(record.lastUsedAt == nil ? "Never used · \(cost)" : cost)
            // Turning it off or on and Share name the exact version the row shows; the switch's call carries the new state as its value.
            let version: [String: PartFace.Value] = ["sense_id": .string(record.id), "version": .int(Int64(record.version))]
            var actions: [PartFace.Action] = []
            if record.status != .draft {
                let on = record.status == .on
                actions.append(.init(id: "sense.switch", label: on ? "Turn off" : "Turn on",
                    call: .init("sense.switch", version.merging(["value": .bool(!on)]) { _, new in new })))
            }
            if record.language != .native {
                actions.append(.init(id: "sense.share", label: "Share sense", doors: ["mac"], call: .init("sense.share", version)))
            }
            return .init(id: senseRowID(record), title: "\(record.corner.surfaceName) · v\(record.version)",
                detail: lines.joined(separator: "\n"), value: state,
                at: record.lastUsedAt.map(NativeTimestampFormat.plainZulu), tone: record.status == .unavailable ? .attention : nil,
                actions: actions.isEmpty ? nil : actions)
        }
        return [.init(id: "senses", title: "Senses", footer: footer,
            rows: rows.isEmpty ? [.init(id: "senses-empty", title: "No senses yet", tone: .quiet)] : rows)]
    }

    struct Ability: Sendable {
        let row: PartFace.Row
        let purpose: String
        let title: String
        let waits: Bool
        var off = false
    }

    @concurrent nonisolated static func grownRows(_ tools: ToolsFacade, dataRoot: URL) async -> Result<[String: Ability], Error> {
        let records: [ToolRecord]
        do { records = try await tools.listAuthored() }
        catch { return .failure(error) }
        let wakeUsage: Result<[String: AbilityStore.WakeUsage], Error>
        do { wakeUsage = .success(try await AbilityStore.wakeUsage(dataRoot: dataRoot)) }
        catch { wakeUsage = .failure(error) }
        return await Task.detached(priority: .userInitiated) {
            Result<[String: Ability], Error>.success(Dictionary(records.map { tool -> (String, Ability) in
                let status = tool.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let word = switch status {
                case "active": "On"
                case "draft": "Draft"
                case "proposed": "Proposed"
                case "disabled": "Off"
                default: "Status unavailable"
                }
                var actions: [PartFace.Action] = []
                var refusal: String?
                let onlyOff = status == "disabled" && tool.candidateDigest == nil && tool.validationErrors?.isEmpty != false
                if tool.status != "active" || tool.candidateDigest != nil {
                    refusal = (tool.candidateDigest ?? tool.codeFingerprint) != nil && tool.keepReview == nil
                        ? "Version unavailable. Read Capabilities again before approving." : tools.keepRefusal(tool, turn: nil)
                    var keep: [String: PartFace.Value] = ["id": .string(tool.id)]
                    if let digest = tool.reviewedKeepDigest { keep["version"] = .string(digest) }
                    if refusal == nil {
                        actions.append(.init(id: "ability.keep", label: onlyOff ? "Turn on" : "Approve", role: .primary, doors: ["mac"],
                                             call: .init("ability.keep", keep)))
                    }
                }
                if tool.status != "disabled" {
                    actions.append(.init(id: "ability.off", label: "Turn off", role: .destructive, doors: ["mac"],
                                         call: .init("ability.off", ["id": .string(tool.id)])))
                }
                var lines = [firstLine(tool.description)] + (refusal.map { ["Approve unavailable: " + $0] } ?? [])
                let wakes = tool.fields["wake"]?.arrayValue?.isEmpty == false
                switch wakeUsage {
                case .success(let usage):
                    if let part = usage[tool.id] { lines.append(part.line) }
                    else if wakes { lines.append(AbilityStore.WakeUsage().line) }
                case .failure(let error):
                    if wakes { lines.append("Unasked wake evidence unavailable: " + error.localizedDescription) }
                }
                let tone: PartFace.Tone
                if tool.validationErrors?.isEmpty == false { tone = .failed }
                else { tone = status == "active" ? .done : status == "disabled" ? .quiet : .attention }
                let row = PartFace.Row(id: abilityRowID(tool), title: tool.name, detail: lines.joined(separator: "\n"), value: word,
                    tone: tone, open: "page:capabilities/" + abilityRowID(tool), actions: actions.isEmpty ? nil : actions)
                let subject = purpose(tool)
                return ("tool:" + tool.id, Ability(row: row, purpose: subject.key, title: subject.title,
                    waits: tone != .done || tool.candidateDigest != nil, off: onlyOff))
            }, uniquingKeysWith: { first, _ in first }))
        }.value
    }

    nonisolated static func purpose(_ tool: ToolRecord) -> (key: String, title: String) {
        let face = tool.fields["face"]?.objectValue ?? [:]
        if face["page"] == nil, face["projection"] == .bool(true) { return ("pages", "Pages I draw") }
        let verbs = (tool.fields["answers"]?.objectValue?.keys.sorted() ?? []) + [face["action"]?.stringValue].compactMap { $0 } + (tool.actions ?? [])
        let apps = (tool.permissions ?? []).compactMap { reach -> String? in
            let parts = reach.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, ["app_read", "app_write"].contains(String(parts[0])) else { return nil }
            return parts[1].split(separator: ".").last.map(String.init)
        }
        let declared = [face["page"]?.stringValue].compactMap { $0 } + verbs.map { String($0.prefix { $0 != "." }) } + apps
        let key = (declared.first { !$0.isEmpty } ?? String(tool.id.prefix { $0 != "-" })).lowercased()
        let page = QuietToolPage.page(named: key)
        return (page?.id ?? key, page?.title ?? key.prefix(1).uppercased() + String(key.dropFirst()))
    }

    nonisolated private static func firstLine(_ text: String) -> String {
        String(text.split(whereSeparator: \.isNewline).first ?? "")
    }

    @MainActor static func body(_ engine: NativeAgentEngine) -> PartFaces.Body {
        { [weak engine] item in
            guard let engine else { throw PartCallError(code: "unavailable", message: "The Capabilities owner has closed.") }
            let tools = engine.tools
            if item.hasPrefix("ability.") {
                guard let tool = tools.authored.first(where: { abilityRowID($0) == item }) else { throw staleBody() }
                return abilityDocument(tool)
            }
            if item.hasPrefix("tools."), let bucket = ChatToolCatalogBucket(rawValue: String(item.dropFirst("tools.".count))) {
                return try toolGroupDocument(engine, bucket: bucket)
            }
            if item.hasPrefix("tool."), let catalog = tools.catalog {
                guard let tool = catalog.tools.first(where: { "tool." + $0.name == item }) else { throw staleBody() }
                return toolDocument(tool, status: catalog.status(for: tool).title)
            }
            if item.hasPrefix("skill.") {
                guard let skill = try await tools.refreshSkills(includingSource: true).first(where: { "skill." + $0.id == item }) else {
                    throw staleBody()
                }
                guard let body = skill.body else {
                    throw PartCallError(code: "no_text", message: skill.status == "unavailable" ? skill.description : "This guidance has no text to show.")
                }
                return body
            }
            throw staleBody()
        }
    }

    private static func toolDocument(_ tool: ChatCatalogTool, status: String) -> String {
        var lines = [tool.name + " — " + status, tool.description.isEmpty ? "An additional tool I can use for your tasks." : tool.description]
        if let parameters = tool.parametersPreview { lines.append("Takes " + parameters) }
        if let via = tool.dispatchableVia { lines.append("Runs through " + via) }
        return lines.joined(separator: "\n")
    }

    private static func staleBody() -> PartCallError {
        .init(code: "stale_row", message: "That row is no longer on Capabilities. Read Capabilities again.")
    }

    private static func abilityDocument(_ tool: ToolRecord) -> String {
        var notes: [String] = [tool.name]
        func note(_ title: String, _ text: String?) {
            guard let text, !text.isEmpty else { return }
            notes.append(title + ":\n" + text)
        }
        func json(_ title: String, _ value: JSONValue) {
            do { note(title, try value.serialize(pretty: true)) }
            catch { note(title, "Could not be shown: " + error.localizedDescription) }
        }
        note("About", tool.description)
        var facts: [String] = tool.autoCreated == true ? ["Written by me"] : []
        if let validation = tool.validationStatus { facts.append("Validation: \(validation)") } else { facts.append("Untested") }
        if let uses = tool.useCount { facts.append("Used \(uses) times") } else { facts.append("Use count not recorded") }
        note("Status", facts.joined(separator: " · "))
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

    static func chatTools(_ engine: NativeAgentEngine) async -> [PartFace.Section] {
        let (tools, policy, policyError) = await MainActor.run {
            ((catalog: engine.tools.catalog, catalogLoadError: engine.tools.catalogLoadError, authored: engine.tools.authored),
             engine.trust.policy, engine.trust.policyReadError)
        }
        let readAgain = PartFace.Action(id: "tools.read", label: "Read again", call: .init("tools.refresh"))
        guard let catalog = tools.catalog else {
            if let failure = tools.catalogLoadError {
                return [.init(id: "tools", title: "Chat tools", rows: [.init(id: "tools.count", title: "The tool list could not be read",
                    detail: failure, tone: .failed, actions: [readAgain])])]
            }
            return [.init(id: "tools", title: "Chat tools", style: .waiting, rows: [.init(id: "tools-wait", title: "Reading the tools")])]
        }
        // The abilities above are not listed again; a blank or repeated name is withheld rather than drawn as an arbitrary record.
        let grown = Set(tools.authored.map(\.id))
        let runtime = catalog.tools.filter { !grown.contains($0.name) }
        let names = runtime.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
        let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
        let shown = zip(runtime, names).filter { !$0.1.isEmpty && counts[$0.1] == 1 }.map { $0.0 }
        var groups: [ChatToolCatalogBucket: [ChatCatalogTool]] = [:]
        for tool in shown {
            let bucket = catalog.displayBucket(for: tool)
            groups[bucket, default: []].append(tool)
        }
        var header: [PartFace.Row] = [.init(id: "tools.count", title: "Chat tools", value: shown.count == catalog.tools.count
            ? "\(catalog.tools.count) chat tools" : "\(shown.count) of \(catalog.tools.count) chat tools shown", actions: [readAgain])]
        if let failure = tools.catalogLoadError {
            header.append(.init(id: "tools.stale", title: "Showing the tools that loaded last time",
                detail: "The latest read failed: " + failure, tone: .failed))
        }
        if runtime.count > shown.count {
            let withheld = runtime.count - shown.count
            header.append(.init(id: "tools.withheld", title: "\(withheld) broken or duplicate \(withheld == 1 ? "row was" : "rows were") left out",
                detail: "Read the tools again once the list is fixed.", tone: .failed))
        }
        if let unclassified = groups[.unclassified]?.count {
            header.append(.init(id: "tools.unclassified", title: "\(unclassified) not sorted into a group yet",
                detail: "Whether each is available is shown, but its group has not been checked.", tone: .quiet))
        }
        if let banner = fullMacBanner(catalog, policy: policy, policyError: policyError) {
            header.append(.init(id: "tools.full-mac", title: banner.title, detail: banner.detail, tone: .attention, open: "page:trust"))
        }
        if shown.isEmpty {
            header.append(.init(id: "tools.none", title: "No tools to show", detail: catalog.tools.isEmpty
                ? "The last list that loaded had no tools in it. Read it again to get a current one."
                : "The list came back with \(catalog.tools.count) row\(catalog.tools.count == 1 ? "" : "s"), but none had a usable name.",
                tone: .attention))
        }
        let groupRows = ChatToolCatalogBucket.allCases.compactMap { bucket -> PartFace.Row? in
            guard let members = groups[bucket], !members.isEmpty else { return nil }
            let available = members.filter { [.active, .available, .approval].contains(catalog.status(for: $0)) }.count
            return .init(id: "tools." + bucket.rawValue, title: bucket.title, detail: "\(available) of \(members.count) available now",
                value: "\(members.count)", open: "page:capabilities/tools." + bucket.rawValue)
        }
        return [.init(id: "tools", title: "Chat tools", rows: header + groupRows)]
    }

    @MainActor private static func toolGroupDocument(_ engine: NativeAgentEngine, bucket: ChatToolCatalogBucket) throws -> String {
        guard let catalog = engine.tools.catalog else { throw staleBody() }
        let grown = Set(engine.tools.authored.map(\.id))
        let members = catalog.tools.filter { tool in
            guard !grown.contains(tool.name) else { return false }
            return catalog.displayBucket(for: tool) == bucket
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        guard !members.isEmpty else { throw staleBody() }
        return ([bucket.title + " · \(members.count)"] + members.map { tool in
            toolDocument(tool, status: catalog.status(for: tool).title)
        }).joined(separator: "\n\n")
    }

    private static func fullMacBanner(_ catalog: ChatToolCatalogSnapshot, policy: TrustPolicy?, policyError: String?) -> (title: String, detail: String)? {
        let trustFullMac = policy.map { TrustAccessModeCapabilityCatalog.fullMacGrantIsActive($0) }
        if catalog.fullMacActive {
            guard trustFullMac == false else { return nil }
            return ("Full Mac status needs a fresh read",
                "Full Mac tools are still loaded, but Trust now says Full Mac is off. Read the tools again before relying on this list.")
        }
        if policyError != nil {
            return ("Full Mac tools are locked", "The Trust policy could not be read, so why Full Mac is locked is unknown. Open Trust to see the cause.")
        }
        guard let trustFullMac else {
            return ("Full Mac tools are locked", "Trust has not been read yet. Full Mac tools stay locked until it is.")
        }
        if !trustFullMac {
            return ("Full Mac is off", "File, system, shell and Mac-control tools are locked. Turn Full Mac on in Trust to unlock them.")
        }
        return ("Full Mac tools are locked",
            "Trust says Full Mac is on, but these tools are still locked. Read the tools again; if that does not help, choose Full Mac again on Trust.")
    }

    @concurrent nonisolated static func guidance(_ tools: ToolsFacade) async -> [PartFace.Section] {
        let build = PartFace.Row(id: "guidance.build", title: "Build a skill in chat",
            detail: "Opens chat with the request started in the message box; nothing is sent until you send it.",
            actions: [.init(id: "skill.build", label: "Build in chat", doors: ["mac"], call: .init("skill.build"))])
        let skills: [SkillRecord]
        do { skills = try await tools.refreshSkills(includingSource: false) }
        catch {
            return [.init(id: "guidance", title: "Guidance", rows: [
                .init(id: "guidance-read", title: "Could not read the guidance", detail: error.localizedDescription, tone: .failed), build])]
        }
        guard !skills.isEmpty else {
            return [.init(id: "guidance", title: "Guidance", rows: [.init(id: "guidance-empty", title: "No skills yet",
                detail: "Ask me to build an ability in chat. You can review it here, under My abilities.", tone: .quiet), build])]
        }
        let rows = skills.map { skill -> PartFace.Row in
            let unavailable = skill.status == "unavailable"
            return .init(id: "skill." + skill.id, title: skill.name, detail: firstLine(skill.description),
                value: unavailable ? "Unavailable" : "Built in", tone: unavailable ? .failed : nil, open: "page:capabilities/skill." + skill.id)
        }
        return [.init(id: "guidance", title: "Guidance", footer: "\(skills.count) skills. I pull up the right one when a conversation calls for it; "
            + "the full text loads only when it is needed.", rows: rows + [build])]
    }
}
