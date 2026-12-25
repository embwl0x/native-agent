import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `Parts+AfterUpdate.swift` | The lines of the agent's own standing abilities that name an act, an argument or an answer field this build no longer has, with what has its place, told as one happening of the body and never the same list twice; an ability found sound that calls only the body's own acts is not read again until it or the build changes |

extension Parts {
    struct Named: Sendable {
        let id: String
        let line: Int?
        let words: String
        let version: String
        let call: String
        var field: String?
        var statement: String?
        var broken = true

        var item: String { "repairs:" + call + (field.map { ":" + $0 } ?? "") }

        var value: JSONValue {
            var row: [String: JSONValue] = ["id": .string(id), "version": .string(version), "call": .string(call), "item": .string(item)]
            if broken { row["problem"] = .string(words) }
            row["line"] = line.map { .int(Int64($0)) }
            row["statement"] = statement.map(JSONValue.string)
            row["field"] = field.map(JSONValue.string)
            return .object(row)
        }
    }

    static func tellAfterUpdate(dataRoot: URL, host: any OwnedProgramToolHost) async {
        do {
            let named = try await Parts(root: dataRoot).namesGone(host: host)
            guard !named.isEmpty else { return }
            let lines = named.map { name in
                let at = name.line.map { " line \($0)" } ?? ""
                return AgentScreen.clip("\(name.id)\(at) \(name.item) \(name.words)", 260)
            }
            var told: [String] = [], left = Happening.showsLimit - 120
            for line in lines {
                guard line.count + 1 <= left else { break }
                left -= line.count + 1
                told.append(line)
            }
            if told.count < lines.count { told.append("and \(lines.count - told.count) more, in app {\"page\":\"tools\",\"item\":\"repairs:\"}") }
            let abilities = Set(named.map(\.id)).count
            let identity = named.map { "\($0.id)@\($0.version) \($0.line ?? 0) \($0.item) \($0.words)" }
            try await Attention.postChecked(Happening(.body, subject: "parts", door: "stem", who: "self",
                words: "The app changed: \(lines.count == 1 ? "one line" : "\(lines.count) lines") in \(abilities == 1 ? "an ability" : "\(abilities) abilities") "
                    + "of yours \(lines.count == 1 ? "names" : "name") what it no longer has. Open the item on Tools. ability.save takes why and repairs.",
                once: "names_gone:" + SHA256Hex.of(utf8: identity.joined(separator: "\n")), shows: told.joined(separator: "\n")), dataRoot: dataRoot)
        } catch {
            ModuleLog.app("[parts] whether an ability names what this build no longer has could not be read: %@", error.localizedDescription)
        }
    }

    private func namesGone(host: any OwnedProgramToolHost) async throws -> [Named] {
        let stamps = try abilities.stamps()
        let kept = NativeAgentBuildIdentity.current.sourceContentID.map { KeptReadings(root.appendingPathComponent("body/sound_abilities.json"), form: $0) }
        let held = kept?.read() ?? [:]
        var named: [Named] = [], sound: [String: String] = [:]
        for file in try abilities.files(kind: .part, includeProposals: false).sorted(by: { $0.id < $1.id })
        where file.record["status"] == .string("active") && file.pathExtension == "js" && !AbilityStore.isSeed(file) {
            if let stamp = held[file.id], stamp == stamps[file.id] {
                sound[file.id] = stamp
                continue
            }
            do {
                let candidate = try store.selection(file).candidate
                let (gone, bodyAlone) = try await passages(candidate, host: host, turn: nil)
                named += gone
                if gone.isEmpty, bodyAlone { sound[file.id] = stamps[file.id] }
            } catch { ModuleLog.app("[parts] %@ could not be read against this build: %@", file.id, error.localizedDescription) }
        }
        if sound != held { kept?.keep(sound) }
        return named
    }

    func passages(_ candidate: OwnedProgramStore.Candidate, host: any OwnedProgramToolHost, turn: Turn?,
                  item: String = "repairs:") async throws -> (gone: [Named], bodyAlone: Bool) {
        let id = candidate.id, version = candidate.digest
        let source = candidate.program.source
        let analysis = try await OwnedProgramRunner(dataRoot: root).analyze(source)
        let host = host.viewed()
        var named: [Named] = []
        func include(_ name: Named) {
            let match = item == "repairs:" ? name.broken : (item == name.item || item == "repairs:" + name.call)
            if match { named.append(name) }
        }
        func statement(_ span: [Int]) -> String {
            (source as NSString).substring(with: NSRange(location: span[0], length: span[1] - span[0]))
        }
        for verb in Hand.entries(in: candidate.manifest.objectValue?["answers"]) {
            if let problem = try Hand.refusal(verb) {
                include(Named(id: id, line: nil, words: "stands before \(verb) as my hand, and \(problem)", version: version, call: verb))
            }
        }
        let before = Dictionary((candidate.dependencyShapes.objectValue ?? [:]).map { (ToolNameAliases.actionKey($0.key), $0.value) },
                                uniquingKeysWith: { first, _ in first })
        let stale = try staleCalls(analysis.calls, of: candidate, host: host)
        let problems = Dictionary(uniqueKeysWithValues: stale.map { ($0.index, $0.problem) })
        var bodyAlone = true
        for (index, call) in analysis.calls.literal.enumerated() where !(call.primitive && ToolHost.primitives.contains(call.spelling)) {
            let action = try host.action(call.id)
            if action == nil || action?.partID != nil || call.id.hasPrefix("sense.") { bodyAlone = false }
            let key = ToolNameAliases.actionKey(call.id)
            var problem: String?
            if let issue = problems[index] {
                let form = try AppActions.action(call.id, dataRoot: root, turn: turn).map { ". It takes " + $0.line } ?? ""
                problem = "\(call.id): \(issue)\(form)"
            } else if let old = before[key], old.objectValue?["id"] != nil, !key.hasPrefix("sense."), !key.hasPrefix("authored."),
                      try host.dependencyShape(call.id) == nil {
                problem = "\(call.id) is gone. app {\"find\":\"\(call.id)\"} shows what is near it"
            }
            if problem != nil || item != "repairs:" {
                include(Named(id: id, line: call.line, words: problem ?? "", version: version, call: call.id,
                    statement: statement(analysis.passages[index]), broken: problem != nil))
            }
        }
        let unread = try AppActions.unread(in: analysis, dataRoot: root, turn: turn)
        for read in analysis.reads {
            let problem = unread.first { $0.call == read.call && $0.field == read.field && $0.span == read.span && $0.line == read.line }
            if problem != nil || item != "repairs:" {
                include(Named(id: id, line: read.line, words: problem.map { "\($0.call): " + $0.problem } ?? "", version: version,
                    call: read.call, field: read.field, statement: statement(read.span), broken: problem != nil))
            }
        }
        return (named, bodyAlone)
    }

    func repairPage(_ item: String, host: any OwnedProgramToolHost, turn: Turn) async throws -> JSONValue {
        let files = try abilities.files(kind: .part, includeProposals: false)
        var matches: [JSONValue] = [], errors: [JSONValue] = []
        for file in files.sorted(by: { $0.id < $1.id }) where file.pathExtension == "js" {
            try Task.checkCancellation()
            do {
                let candidate = try store.selection(file).candidate
                let found = try await passages(candidate, host: host, turn: turn, item: item)
                matches += found.gone.map(\.value)
            } catch {
                try Task.checkCancellation()
                errors.append(.object(["id": .string(file.id), "error": .string(error.localizedDescription)]))
            }
        }
        return .object(["page": .string("tools"), "item": .string(item), "status": .string(errors.isEmpty ? "ok" : "partial"),
            "passages": .array(matches), "unreadable": .array(errors),
            "save": .string("ability.save {why, repairs:[{id,version,edits:[{old,new}]}]}. Each version is checked separately.")])
    }
}
